# Job 3: the new model and today's on the tuning sets. Score data/final the same way, once, after every choice is made.
. ./env.sh
aws s3 cp $STORE/model/model-q40.gguf model/ --only-show-errors
serve model/model-q40.gguf
python3 code/evaluate.py --server http://127.0.0.1:8080 --out out/tuning/half --plain --prompt code/training-prompt.txt $(cases data/tuning) --parallel 24
stop
serve e4b.gguf
python3 code/evaluate.py --server http://127.0.0.1:8080 --out out/tuning/e4b $(cases data/tuning) --parallel 24
stop
aws s3 sync out $STORE/out --only-show-errors
python3 code/score.py data/tuning out/tuning/e4b out/tuning/half
