# Job 2: a 100-step check of the weights, speed and memory, then the training run (95 minutes on an L4).
python3 code/train.py data/train.jsonl code/training-prompt.txt smoke $STORE/none --smoke --steps 100
python3 code/train.py data/train.jsonl code/training-prompt.txt model $STORE/model
bash code/package.sh model/merged model/model
aws s3 cp model/model-q40.gguf $STORE/model/ --only-show-errors
