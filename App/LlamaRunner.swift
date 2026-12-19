#if canImport(llama) && !targetEnvironment(simulator)
import Foundation
import llama

/// One GGUF chat model loaded through llama.cpp answering with greedy decoding.
///
/// Big Polish runs only in the app, never the keyboard: a keyboard is stopped
/// at about 177 MB, and loading Gemma 4 E4B alone took 180 MB even with small
/// GPU batches and an 8-bit cache (iPhone Air). So this is set up for speed
/// rather than a small footprint: the weights are memory-mapped (clean
/// file pages iOS can drop and read back, not counted as the app's own
/// memory), and prompts are prefilled 512 tokens at a time.
///
/// Answers mostly repeat the text they correct, so decoding guesses ahead by
/// copying from the prompt ("prompt lookup"): when the last few tokens written
/// also appear in the prompt, the tokens that followed them there are checked
/// in one batch, and every one the model agrees with is kept at the cost of a
/// single step. The output is the same as plain greedy decoding.
final class LlamaRunner {
    enum Failure: LocalizedError {
        case load, context, tooLong, answerRanOn, decode(Int32)

        var errorDescription: String? {
            switch self {
            case .load: "Big Polish didn't load. Try downloading it again in Settings."
            case .context: "Big Polish didn't start. Close other apps and try again."
            case .tooLong: "That's too long for Big Polish at once. Try a shorter piece."
            case .answerRanOn: "Big Polish went wrong on this one and nothing was changed."
            case .decode(let code): "Big Polish failed (llama.cpp error \(code))."
            }
        }
    }

    /// One piece of a prompt. `special` pieces are the chat template, where text
    /// like `<start_of_turn>` must become control tokens; the person's text goes
    /// in a non-special piece, so it can't rewrite the template.
    struct Segment {
        let text: String
        let special: Bool
    }

    /// Room for a 1,200-character piece (`BigPolish.pieces`) of dense text, its
    /// answer at twice its length, and the ~300-token prompt.
    static let maximumContextTokens = 8192
    private static let batchTokens = 512
    /// How many tokens of the answer must match the prompt before copying ahead from it.
    private static let lookupMatchTokens = 3
    /// How many prompt tokens to check in one step.
    private static let lookupDraftTokens = 12

    let processor: BigPolishEngine.Processor
    private let model: OpaquePointer
    /// How the last answer's time split between reading the prompt and writing.
    private(set) var lastTimings = ""
    private let vocab: OpaquePointer

    private static let backend: Void = {
        llama_backend_init()
        llama_log_set({ _, _, _ in }, nil)
    }()

    init(modelPath: String, processor: BigPolishEngine.Processor) throws {
        self.processor = processor
        _ = Self.backend
        var modelParams = llama_model_default_params()
        // Copying the weights into the app's own memory measured no faster on
        // an iPhone Air and costs gigabytes of the app's ~6 GB limit.
        modelParams.load_mode = LLAMA_LOAD_MODE_MMAP
        modelParams.n_gpu_layers = processor == .gpu ? 999 : 0
        // A nil devices pointer lets llama.cpp discover Metal. An empty,
        // null-terminated list excludes it even for individual operations.
        var endOfDevices: OpaquePointer?
        let loaded = withUnsafeMutablePointer(to: &endOfDevices) { emptyDevices in
            if processor == .cpu { modelParams.devices = emptyDevices }
            return llama_model_load_from_file(modelPath, modelParams)
        }
        guard let model = loaded else { throw Failure.load }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            throw Failure.load
        }
        self.model = model
        self.vocab = vocab
    }

    deinit {
        llama_model_free(model)
    }

    /// How many tokens `text` is, for sizing an answer.
    func tokenCount(_ text: String) throws -> Int {
        try tokenize(text, addBOS: false, special: false).count
    }

    /// Continues the prompt until the model ends its answer, which may run to `answerTokens`.
    func complete(_ segments: [Segment], answerTokens: Int) throws -> String {
        var prompt: [llama_token] = []
        for (index, segment) in segments.enumerated() {
            prompt += try tokenize(segment.text, addBOS: index == 0, special: segment.special)
        }
        let contextTokens = prompt.count + answerTokens + Self.lookupDraftTokens + 8
        guard contextTokens <= Self.maximumContextTokens else { throw Failure.tooLong }

        var params = llama_context_default_params()
        params.offload_kqv = processor == .gpu
        params.op_offload = processor == .gpu
        params.n_ctx = UInt32(contextTokens)
        params.n_batch = UInt32(Self.batchTokens)
        params.n_ubatch = UInt32(Self.batchTokens)
        params.n_seq_max = 1
        params.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        // Gemma's sliding-window layers otherwise keep only the window, and a
        // rejected look-ahead could have overwritten cells still in it.
        params.swa_full = true
        params.n_threads = 4
        params.n_threads_batch = 4
        params.no_perf = true
        guard let context = llama_init_from_model(model, params) else { throw Failure.context }
        defer { llama_free(context) }

        let started = Date()
        var batch = llama_batch_init(Int32(Self.batchTokens), 0, 1)
        defer { llama_batch_free(batch) }

        // Prefill; only the prompt's last position needs scores.
        var start = 0
        while start < prompt.count {
            try Task.checkCancellation()
            let end = min(start + Self.batchTokens, prompt.count)
            fill(&batch, tokens: prompt[start..<end], firstPosition: start, scoreLastOnly: end == prompt.count)
            let status = llama_decode(context, batch)
            guard status == 0 else { throw Failure.decode(status) }
            start = end
        }
        EventLog.write(String(format: "big polish prefilled %d tokens in %.2fs", prompt.count, Date().timeIntervalSince(started)))

        llama_synchronize(context)
        let decodeStarted = Date()
        var written: [llama_token] = []
        var next = argmax(context, outputIndex: Int32(batch.n_tokens - 1))
        var steps = 0
        let memory = llama_get_memory(context)
        while true {
            try Task.checkCancellation()
            if llama_vocab_is_eog(vocab, next) { break }
            written.append(next)
            guard written.count < answerTokens else {
                let ending = String(decoding: detokenize(written.suffix(40)), as: UTF8.self)
                EventLog.write("big polish answer ran past \(answerTokens) tokens; it ended: \(ending)")
                throw Failure.answerRanOn
            }
            let position = prompt.count + written.count - 1
            let draft = lookup(in: prompt, after: written)
            fill(&batch, tokens: ([next] + draft)[...], firstPosition: position, scoreLastOnly: false)
            let status = llama_decode(context, batch)
            guard status == 0 else { throw Failure.decode(status) }
            steps += 1
            // Keep each drafted token the model would have written itself.
            var accepted = 0
            var predicted = argmax(context, outputIndex: 0)
            while accepted < draft.count, predicted == draft[accepted], !llama_vocab_is_eog(vocab, predicted) {
                written.append(predicted)
                accepted += 1
                predicted = argmax(context, outputIndex: Int32(accepted))
            }
            if accepted < draft.count {
                // Forget the rejected guesses, so the next step writes over them.
                _ = llama_memory_seq_rm(memory, 0, llama_pos(position + 1 + accepted), -1)
            }
            next = predicted
        }
        lastTimings = String(format: "prefill %d tokens %.2fs, wrote %d tokens in %d steps %.2fs",
                             prompt.count, decodeStarted.timeIntervalSince(started),
                             written.count, steps, Date().timeIntervalSince(decodeStarted))
        EventLog.write("big polish " + lastTimings)
        // Pieces can split a multi-byte character, so decode once at the end.
        return String(decoding: detokenize(written[...]), as: UTF8.self)
    }

    /// The prompt tokens that followed the last place the answer's latest tokens appear in it.
    private func lookup(in prompt: [llama_token], after written: [llama_token]) -> [llama_token] {
        let size = Self.lookupMatchTokens
        guard written.count >= size, prompt.count > size else { return [] }
        let tail = Array(written.suffix(size))
        var index = prompt.count - size - 1
        while index >= 0 {
            if prompt[index] == tail[0], Array(prompt[index..<(index + size)]) == tail {
                let from = index + size
                return Array(prompt[from..<min(from + Self.lookupDraftTokens, prompt.count)])
            }
            index -= 1
        }
        return []
    }

    private func fill(_ batch: inout llama_batch, tokens: ArraySlice<llama_token>, firstPosition: Int, scoreLastOnly: Bool) {
        batch.n_tokens = Int32(tokens.count)
        for (offset, token) in tokens.enumerated() {
            batch.token[offset] = token
            batch.pos[offset] = llama_pos(firstPosition + offset)
            batch.n_seq_id[offset] = 1
            batch.seq_id[offset]![0] = 0
            batch.logits[offset] = (!scoreLastOnly || offset == tokens.count - 1) ? 1 : 0
        }
    }

    private func argmax(_ context: OpaquePointer, outputIndex: Int32) -> llama_token {
        let count = Int(llama_vocab_n_tokens(vocab))
        let scores = llama_get_logits_ith(context, outputIndex)!
        var best = 0
        var bestScore = scores[0]
        for index in 1..<count where scores[index] > bestScore {
            best = index
            bestScore = scores[index]
        }
        return llama_token(best)
    }

    private func tokenize(_ text: String, addBOS: Bool, special: Bool) throws -> [llama_token] {
        let utf8Count = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 8)
        let count = llama_tokenize(vocab, text, utf8Count, &tokens, Int32(tokens.count), addBOS, special)
        guard count >= 0 else { throw Failure.tooLong }
        return Array(tokens.prefix(Int(count)))
    }

    private func detokenize(_ tokens: ArraySlice<llama_token>) -> Data {
        var output = Data()
        var buffer = [CChar](repeating: 0, count: 64)
        for token in tokens {
            var length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            if length < 0 {
                buffer = [CChar](repeating: 0, count: Int(-length))
                length = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
            }
            output.append(contentsOf: buffer.prefix(Int(max(0, length))).map { UInt8(bitPattern: $0) })
        }
        return output
    }
}
#endif
