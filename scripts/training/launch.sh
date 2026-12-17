#!/bin/bash
# Starts a training run on one spot GPU machine and keeps one running until
# the run finishes or the deadline passes.
#
# Usage: scripts/training/launch.sh REGION RUN_NAME HOURS PAIRS.jsonl VERB_FORMS GRAMMAR_ROWS [train.py options]
#
# PAIRS.jsonl may instead be the s3://.../data/NAME folder an earlier launch
# uploaded, to train on the same pairs without having them on this computer.
# With GRAMMAR_DATA set to the folder scripts/frozen/build_grammar.py wrote
# into, its learners' sentences are trained on and its grammar tuning set is
# scored during the run; so are c4-pairs.jsonl (from c4_pairs.py),
# realword-pairs.jsonl (from realword_pairs.py), and informal-pairs.jsonl
# (from scripts/frozen/build_informal.py), if present there.
# With HC3_DATA_PREFIX set (e.g. s3://bucket/data/hc3-v1), box.sh caches and
# reuses 30M-line filtered C4_200M grammar pairs + 1.2M real-word typo pairs
# directly on S3 so spot restarts never rebuild them. Set LEXICON to the local
# lexicon.tsv path when building realword-pairs.jsonl for the first time.
# With TYPES set ("g6.2xlarge g5.2xlarge"), only those machine types are used.
# With SPOT_STRATEGY set (default: capacity-optimized), sets EC2 Fleet allocation.
set -euo pipefail
region=$1 run=$2 hours=$3 pairs=$4 verb_forms=$5 grammar_rows=$6
shift 6
hc3_prefix="${HC3_DATA_PREFIX:-}"
hc3_prefix="${hc3_prefix%/}"
if [[ -n $hc3_prefix ]] && ! aws s3 ls "$hc3_prefix/realword-pairs.jsonl.gz" >/dev/null 2>&1; then
  if [[ -z ${LEXICON:-} || ! -f ${LEXICON:-} ]]; then
    echo "LEXICON must point to lexicon.tsv when HC3_DATA_PREFIX has no cached realword-pairs.jsonl.gz" >&2
    exit 1
  fi
fi
here=$(cd "$(dirname "$0")" && pwd)
account=$(aws sts get-caller-identity --query Account --output text)
bucket=simplepolish-training-$region-$account
store=s3://$bucket/runs/$run
if [[ $pairs == s3://* ]]; then data=${pairs%/}; else data=s3://$bucket/data/$(shasum -a 256 "$pairs" | cut -c1-16); fi
deadline=$(( $(date +%s) + hours * 3600 ))

if aws s3 ls "$store/fleet.txt" >/dev/null; then
  echo "run $run already has files in $store; choose another RUN_NAME" >&2
  exit 1
fi
aws s3api head-bucket --bucket "$bucket" 2>/dev/null || aws s3 mb "s3://$bucket" --region "$region"
if ! aws s3 ls "$data/pairs.jsonl.gz" >/dev/null; then
  gzip -c "$pairs" | aws s3 cp - "$data/pairs.jsonl.gz" --region "$region"
  aws s3 cp "$verb_forms" "$data/verb-form-vocab.txt" --only-show-errors
  aws s3 cp "$grammar_rows" "$data/grammar-rows.jsonl" --only-show-errors
fi
aws s3 cp "$here/train.py" "$store/code/scripts/training/train.py" --only-show-errors
aws s3 cp "$here/c4_pairs.py" "$store/code/scripts/training/c4_pairs.py" --only-show-errors
aws s3 cp "$here/realword_pairs.py" "$store/code/scripts/training/realword_pairs.py" --only-show-errors
aws s3 sync "$here/../frozen" "$store/code/scripts/frozen" --exclude "*" --include score.py \
  --include spelling-tuning.json --include informal-tuning.json \
  --include "*-words.txt" --include "*-sentences.txt" \
  --include spelling-fitting.json --include spelling-frozen.json \
  --include informal-fitting.json --include informal-frozen.json --only-show-errors
if [[ -n ${LEXICON:-} && -f ${LEXICON:-} ]]; then
  aws s3 cp "$LEXICON" "$store/code/lexicon.tsv" --only-show-errors
fi
if [[ -n ${GRAMMAR_DATA:-} ]]; then
  aws s3 cp "$GRAMMAR_DATA/grammar-pairs.jsonl" "$store/code/grammar-pairs.jsonl" --only-show-errors
  aws s3 cp "$GRAMMAR_DATA/grammar-tuning.json" "$store/code/scripts/frozen/grammar-tuning.json" --only-show-errors
  if [[ -f $GRAMMAR_DATA/c4-pairs.jsonl ]]; then aws s3 cp "$GRAMMAR_DATA/c4-pairs.jsonl" "$store/code/c4-pairs.jsonl" --only-show-errors; fi
  if [[ -f $GRAMMAR_DATA/realword-pairs.jsonl ]]; then aws s3 cp "$GRAMMAR_DATA/realword-pairs.jsonl" "$store/code/realword-pairs.jsonl" --only-show-errors; fi
  if [[ -f $GRAMMAR_DATA/informal-pairs.jsonl ]]; then aws s3 cp "$GRAMMAR_DATA/informal-pairs.jsonl" "$store/code/informal-pairs.jsonl" --only-show-errors; fi
fi

user_data=$(sed -e "s|__STORE__|$store|" -e "s|__DATA__|$data|" -e "s|__DEADLINE__|$deadline|" \
  -e "s|__HC3_DATA_PREFIX__|$hc3_prefix|" -e "s|__TRAIN_ARGUMENTS__|$*|" "$here/box.sh" | base64 | tr -d '\n')
image=$(aws ssm get-parameter --region "$region" --query Parameter.Value --output text \
  --name /aws/service/deeplearning/ami/x86_64/oss-nvidia-driver-gpu-pytorch-2.7-ubuntu-22.04/latest/ami-id)
template=$(aws ec2 create-launch-template --region "$region" --launch-template-name "simplepolish-$run-$deadline" \
  --query LaunchTemplate.LaunchTemplateId --output text --launch-template-data "{
    \"ImageId\": \"$image\", \"UserData\": \"$user_data\",
    \"IamInstanceProfile\": {\"Name\": \"allow-s3-access\"},
    \"InstanceInitiatedShutdownBehavior\": \"terminate\",
    \"BlockDeviceMappings\": [{\"DeviceName\": \"/dev/sda1\", \"Ebs\": {\"VolumeSize\": 150, \"VolumeType\": \"gp3\", \"DeleteOnTermination\": true}}],
    \"TagSpecifications\": [{\"ResourceType\": \"instance\", \"Tags\": [{\"Key\": \"Name\", \"Value\": \"simplepolish-$run\"}]}]}")

overrides=""
for subnet in $(aws ec2 describe-subnets --region "$region" --filters Name=default-for-az,Values=true --query 'Subnets[].SubnetId' --output text); do
  for type in ${TYPES:-g6.xlarge g6.2xlarge g5.xlarge g5.2xlarge g4dn.xlarge g4dn.2xlarge}; do
    overrides="$overrides{\"InstanceType\": \"$type\", \"SubnetId\": \"$subnet\"},"
  done
done
fleet=$(aws ec2 create-fleet --region "$region" --type maintain --query FleetId --output text \
  --valid-until "$(date -u -r "$deadline" +%Y-%m-%dT%H:%M:%SZ)" --terminate-instances-with-expiration \
  --target-capacity-specification TotalTargetCapacity=1,DefaultTargetCapacityType=spot \
  --spot-options AllocationStrategy=${SPOT_STRATEGY:-capacity-optimized},InstanceInterruptionBehavior=terminate \
  --launch-template-configs "[{\"LaunchTemplateSpecification\": {\"LaunchTemplateId\": \"$template\", \"Version\": \"\$Latest\"}, \"Overrides\": [${overrides%,}]}]")
echo "$fleet" | aws s3 cp - "$store/fleet.txt"
echo "fleet $fleet in $region, results in $store, ends $(date -r "$deadline")"
