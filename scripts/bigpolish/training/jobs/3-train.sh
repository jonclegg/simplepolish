# Job 3: the full run (two hours on an L4), then the top-up (12 minutes).
aws s3 sync $STORE/data data --only-show-errors
docker rm -f server || true
python3 code/train.py data/full.jsonl code/training-prompt.txt full $STORE/full
python3 code/train.py data/topup.jsonl code/training-prompt.txt topup $STORE/topup --start-from full/checkpoint/state.pt --learning-rate 5e-5
bash code/package.sh topup/merged topup/model
aws s3 cp topup/model-q40.gguf $STORE/topup/ --only-show-errors
