#!/bin/bash
# Runs on the training machine when it starts. launch.sh fills in the __NAMES__.
# A machine that replaces a reclaimed one runs this again and train.py carries
# on from the last save in the store.
set -euxo pipefail
STORE=__STORE__
DATA=__DATA__
DEADLINE=__DEADLINE__  # seconds since 1970; the fleet ends then too
TRAIN_ARGUMENTS="__TRAIN_ARGUMENTS__"
GECTOR_COMMIT=a4a342e

# Backstop in case the fleet fails to end this machine at the deadline.
minutes=$(( (DEADLINE - $(date +%s)) / 60 + 10 ))
if [ "$minutes" -le 10 ]; then shutdown -h now; fi
shutdown -h +"$minutes"

mkdir -p /mnt/work && chown ubuntu:ubuntu /mnt/work
log=/mnt/work/run-$(date +%s).log
(while true; do sleep 60; aws s3 cp "$log" "$STORE/logs/$(basename "$log")" --only-show-errors || true; done) &

# A finished or failed run leaves this machine idle instead of shutting it
# down: the fleet would start a replacement for a machine that shut down.
idle() { echo "$1" | tee -a "$log"; aws s3 cp "$log" "$STORE/logs/$(basename "$log")" --only-show-errors || true; sleep infinity; }
if aws s3 ls "$STORE/done.json"; then idle "already finished"; fi
if aws s3 ls "$STORE/failed.txt"; then idle "an earlier machine failed; see failed.txt"; fi

status=0
su - ubuntu -c "
set -euxo pipefail
exec > >(tee -a $log) 2>&1
source /opt/pytorch/bin/activate
pip install -q 'transformers==4.57.3' safetensors huggingface_hub numpy
cd /mnt/work
aws s3 sync $STORE/code/ code/ --only-show-errors
aws s3 cp $DATA/pairs.jsonl.gz - | gunzip > pairs.jsonl
aws s3 cp $DATA/verb-form-vocab.txt . --only-show-errors
aws s3 cp $DATA/grammar-rows.jsonl . --only-show-errors
if [ -f code/grammar-pairs.jsonl ]; then cp code/grammar-pairs.jsonl .; fi
if [ -f code/c4-pairs.jsonl ]; then cp code/c4-pairs.jsonl .; fi
if [ -f code/informal-pairs.jsonl ]; then cp code/informal-pairs.jsonl .; fi
git clone https://github.com/gotutiyan/gector gector-repo && git -C gector-repo checkout $GECTOR_COMMIT
python3 -u code/scripts/training/train.py --work /mnt/work --store $STORE --workers \$(( \$(nproc) - 2 )) $TRAIN_ARGUMENTS
" || status=$?

if [ "$status" -eq 0 ]; then idle "finished"; fi
if [ "$status" -eq 75 ]; then idle "reclaimed; state is saved"; fi
tail -50 "$log" > /mnt/work/failed.txt
aws s3 cp /mnt/work/failed.txt "$STORE/failed.txt" --only-show-errors
idle "failed with status $status"
