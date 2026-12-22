# Job 4: the final tests, against today's model. Qwen judges because Gemma was the teacher.
. ./env.sh; . code/score_job.sh
[ -e topup/model-q40.gguf ] || aws s3 cp $STORE/topup/model-q40.gguf topup/ --only-show-errors
fetch qwen35.gguf unsloth/Qwen3.6-35B-A3B-GGUF/resolve/main/Qwen3.6-35B-A3B-UD-IQ4_XS.gguf
serve topup/model-q40.gguf; answer out/final/half --plain --prompt code/training-prompt.txt $(cases data/final)
serve e4b.gguf; answer out/final/e4b $(cases data/final)
serve qwen35.gguf
python3 code/judge.py http://127.0.0.1:8080 data/final/awkward.json out/final/half/awkward.json out/final/e4b/awkward.json out/judge.json
docker rm -f server
aws s3 sync out $STORE/out --only-show-errors
python3 code/score.py data/final out/final/half out/final/e4b
