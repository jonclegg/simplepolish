#!/usr/bin/env python3
"""Evaluates a GGUF cleanup model on SimplePolish's frozen benchmarks via llama-server.

Usage:
  python3 scripts/evaluate_llm.py MODEL.gguf --out-dir OUT_DIR \
    --cases spelling=scripts/frozen/spelling-frozen.json \
    --cases informal=scripts/frozen/informal-frozen.json \
    --cases grammar=/path/to/grammar-frozen.json
"""
import argparse
import concurrent.futures
import json
import pathlib
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid

SYSTEM_PROMPT = (
    "Fix spelling, grammar, and punctuation errors in the user's text. "
    "Keep the user's exact words, casual tone, slang, names, and phrasing "
    "whenever they are already fine. Return only the corrected text."
)
FROZEN_SCORE_SCRIPT = pathlib.Path(__file__).parent / "frozen" / "score.py"


def start_llama_server(model_path, port, parallel_slots, use_prompt_lookup, log_path, kv_unified=False):
    alias = uuid.uuid4().hex
    command = [
        "llama-server",
        "-m", str(model_path),
        "--alias", alias,
        "--port", str(port),
        "--host", "127.0.0.1",
        "--parallel", str(parallel_slots),
        "--ctx-size", str(max(2048, parallel_slots * 384)),
        "--gpu-layers", "999",
        "--flash-attn", "on",
        "--no-webui",
    ]
    if kv_unified:
        command.append("--kv-unified")
    if use_prompt_lookup:
        command += [
            "--spec-type", "ngram-simple",
            "--spec-ngram-simple-size-n", "2",
            "--spec-ngram-simple-size-m", "32",
            "--spec-ngram-simple-min-hits", "1",
        ]
    log_handle = open(log_path, "w", encoding="utf-8")
    process = subprocess.Popen(
        command,
        stdout=subprocess.DEVNULL,
        stderr=log_handle,
    )
    deadline = time.time() + 90.0
    models_url = f"http://127.0.0.1:{port}/v1/models"
    while time.time() < deadline:
        if process.poll() is not None:
            log_handle.close()
            error_output = pathlib.Path(log_path).read_text(encoding="utf-8", errors="replace")
            raise RuntimeError(f"llama-server exited early ({process.returncode}): {error_output[-1000:]}")
        try:
            with urllib.request.urlopen(models_url, timeout=2) as response:
                if any(model["id"] == alias for model in json.load(response)["data"]):
                    return process, log_handle
                stop_llama_server(process, log_handle)
                raise RuntimeError(f"Unexpected server on port {port}")
        except (urllib.error.URLError, OSError):
            time.sleep(0.5)
    stop_llama_server(process, log_handle)
    raise RuntimeError("timed out waiting for llama-server /v1/models")


def stop_llama_server(process, log_handle):
    process.terminate()
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)
    log_handle.close()


def generate(port, text, system_prompt):
    payload = json.dumps({
        "messages": [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": text},
        ],
        "temperature": 0.0,
        "top_k": 1,
        "max_tokens": max(64, int(len(text.split()) * 2.5) + 32),
        "cache_prompt": True,
    }).encode("utf-8")
    request = urllib.request.Request(
        f"http://127.0.0.1:{port}/v1/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    started = time.perf_counter()
    with urllib.request.urlopen(request, timeout=120) as response:
        body = json.loads(response.read().decode("utf-8"))
    elapsed_ms = (time.perf_counter() - started) * 1000.0
    choice = body["choices"][0]
    return choice["message"]["content"].strip(), elapsed_ms, choice["finish_reason"]


def clean_sentence(port, text):
    output, elapsed, reason = generate(port, text, SYSTEM_PROMPT)
    if reason != "stop":
        raise RuntimeError(f"Incomplete generation: {reason}")
    return output, elapsed


def run_benchmark_set(name, cases_path, output_directory, port, workers):
    cases = json.loads(cases_path.read_text())
    texts = [case["input"] for case in cases]
    outputs = [""] * len(texts)
    latencies = [0.0] * len(texts)
    started = time.perf_counter()

    def task(index_and_text):
        index, text = index_and_text
        cleaned, elapsed_ms = clean_sentence(port, text)
        return index, cleaned, elapsed_ms

    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as executor:
        completed = 0
        for index, cleaned, elapsed_ms in executor.map(task, enumerate(texts)):
            outputs[index] = cleaned
            latencies[index] = elapsed_ms
            completed += 1
            if completed % 250 == 0 or completed == len(texts):
                wall = time.perf_counter() - started
                print(
                    f"[{name}] {completed}/{len(texts)} ({wall:.1f}s wall, "
                    f"median={statistics.median(latencies[:completed]):.0f}ms)",
                    flush=True,
                )

    output_path = output_directory / f"{name}-outputs.json"
    output_path.write_text(json.dumps(outputs, indent=2))
    score_text = subprocess.run(
        [sys.executable, str(FROZEN_SCORE_SCRIPT), str(output_path), "--cases", str(cases_path)],
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    (output_directory / f"{name}-score.txt").write_text(score_text)
    print(f"\n=== {name} ===\n{score_text}", flush=True)
    return outputs


def measure_serial_latency(model_path, sample_texts, port, output_directory):
    """Measures real single-request latency with vs without prompt-lookup decoding."""
    results = {}
    for label, use_lookup in (("plain", False), ("prompt_lookup", True)):
        log_path = output_directory / f"llama-server-{label}.log"
        server, log_handle = start_llama_server(
            model_path, port, parallel_slots=1, use_prompt_lookup=use_lookup, log_path=log_path
        )
        try:
            clean_sentence(port, "Warm up sentence for Metal shader cache.")
            latencies = []
            outputs = []
            for text in sample_texts:
                cleaned, elapsed_ms = clean_sentence(port, text)
                latencies.append(elapsed_ms)
                outputs.append(cleaned)
            results[label] = {
                "mean_ms": statistics.mean(latencies),
                "median_ms": statistics.median(latencies),
                "p90_ms": sorted(latencies)[int(len(latencies) * 0.9)],
                "outputs": outputs,
            }
        finally:
            stop_llama_server(server, log_handle)
    identical = results["plain"]["outputs"] == results["prompt_lookup"]["outputs"]
    print(
        f"\n=== Serial Mac Latency ({len(sample_texts)} sentences) ===\n"
        f"  plain:         mean={results['plain']['mean_ms']:.1f}ms  "
        f"median={results['plain']['median_ms']:.1f}ms  p90={results['plain']['p90_ms']:.1f}ms\n"
        f"  prompt_lookup: mean={results['prompt_lookup']['mean_ms']:.1f}ms  "
        f"median={results['prompt_lookup']['median_ms']:.1f}ms  p90={results['prompt_lookup']['p90_ms']:.1f}ms\n"
        f"  bit-identical: {identical}",
        flush=True,
    )
    return results


def parse_arguments():
    parser = argparse.ArgumentParser()
    parser.add_argument("model", type=pathlib.Path)
    parser.add_argument("--out-dir", type=pathlib.Path, required=True)
    parser.add_argument("--cases", action="append", default=[], help="name=path/to/cases.json")
    parser.add_argument("--port", type=int, default=8091)
    parser.add_argument("--parallel", type=int, default=4)
    parser.add_argument("--latency-sample", type=int, default=40)
    parser.add_argument("--no-lookup", action="store_true")
    parser.add_argument("--kv-unified", action="store_true")
    return parser.parse_args()


def main():
    arguments = parse_arguments()
    arguments.out_dir.mkdir(parents=True, exist_ok=True)
    case_sets = []
    for specification in arguments.cases:
        name, raw_path = specification.split("=", 1)
        case_sets.append((name, pathlib.Path(raw_path)))

    server, log_handle = start_llama_server(
        arguments.model,
        arguments.port,
        parallel_slots=arguments.parallel,
        use_prompt_lookup=not arguments.no_lookup,
        log_path=arguments.out_dir / "llama-server-eval.log",
        kv_unified=arguments.kv_unified,
    )
    try:
        for name, cases_path in case_sets:
            run_benchmark_set(name, cases_path, arguments.out_dir, arguments.port, arguments.parallel)
    finally:
        stop_llama_server(server, log_handle)

    if arguments.latency_sample > 0 and case_sets:
        first_cases = json.loads(case_sets[0][1].read_text())
        step = max(1, len(first_cases) // arguments.latency_sample)
        sample_texts = [first_cases[i]["input"] for i in range(0, len(first_cases), step)][: arguments.latency_sample]
        measure_serial_latency(arguments.model, sample_texts, arguments.port + 1, arguments.out_dir)


if __name__ == "__main__":
    main()
