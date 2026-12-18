#!/bin/bash
# Launches an EC2 Spot GPU instance to
# fine-tune a 4B generative model on the cached v10 S3 datasets and export a
# Q4_K_M GGUF back to S3.
#
# Usage: scripts/training/launch_llm.sh REGION RUN_NAME HOURS [train_llm.py options]
set -euo pipefail
region=$1 run=$2 hours=$3
shift 3

here=$(cd "$(dirname "$0")" && pwd)
account=$(aws sts get-caller-identity --query Account --output text)
bucket=simplepolish-training-$region-$account
store=s3://$bucket/runs/$run
data=${DATA_PREFIX:-s3://$bucket/data/f0921fc72edfa0c5}
hc3_prefix=${HC3_DATA_PREFIX:-s3://$bucket/data/hc3-v1}
extra_code_prefix=${EXTRA_CODE_PREFIX:-s3://$bucket/runs/gector-large-2/code}
deadline=$(( $(date +%s) + hours * 3600 ))

existing=$(aws s3api list-objects-v2 --bucket "$bucket" --prefix "runs/$run/" --max-keys 1 --query "Contents[0].Key" --output text)
if [[ $existing != None ]]; then
  echo "run $run already has files in $store; choose another RUN_NAME" >&2
  exit 1
fi

aws s3 cp "$here/train_llm.py" "$store/code/scripts/training/train_llm.py" --only-show-errors
aws s3 sync "$here/../frozen" "$store/code/scripts/frozen" --exclude "*" \
  --include score.py \
  --include spelling-tuning.json \
  --include informal-tuning.json \
  --only-show-errors

user_data=$(sed \
  -e "s|__STORE__|$store|" \
  -e "s|__DATA__|${data%/}|" \
  -e "s|__HC3_DATA_PREFIX__|${hc3_prefix%/}|" \
  -e "s|__EXTRA_CODE_PREFIX__|${extra_code_prefix%/}|" \
  -e "s|__DEADLINE__|$deadline|" \
  -e "s|__TRAIN_ARGUMENTS__|$*|" \
  "$here/box_llm.sh" | base64 | tr -d '\n')

image=$(aws ssm get-parameter --region "$region" --query Parameter.Value --output text \
  --name /aws/service/deeplearning/ami/x86_64/oss-nvidia-driver-gpu-pytorch-2.7-ubuntu-22.04/latest/ami-id)
template=$(aws ec2 create-launch-template --region "$region" \
  --launch-template-name "simplepolish-$run-$deadline" \
  --query LaunchTemplate.LaunchTemplateId --output text \
  --launch-template-data "{
    \"ImageId\": \"$image\",
    \"UserData\": \"$user_data\",
    \"IamInstanceProfile\": {\"Name\": \"allow-s3-access\"},
    \"InstanceInitiatedShutdownBehavior\": \"terminate\",
    \"BlockDeviceMappings\": [{\"DeviceName\": \"/dev/sda1\", \"Ebs\": {\"VolumeSize\": 200, \"VolumeType\": \"gp3\", \"DeleteOnTermination\": true}}],
    \"TagSpecifications\": [{\"ResourceType\": \"instance\", \"Tags\": [{\"Key\": \"Name\", \"Value\": \"simplepolish-$run\"}]}]
  }")

subnets=$(aws ec2 describe-subnets --region "$region" \
  --filters Name=default-for-az,Values=true \
  --query 'Subnets[?AvailabilityZone!=`us-east-1c`].SubnetId' --output text)

build_overrides() {
  local result=""
  for subnet in $subnets; do
    for type in $1; do
      result="$result{\"InstanceType\": \"$type\", \"SubnetId\": \"$subnet\"},"
    done
  done
  echo "${result%,}"
}

spot_overrides=$(build_overrides "${TYPES:-g6e.2xlarge g6e.xlarge g6.2xlarge g5.2xlarge g6.xlarge g5.xlarge}")
response=$(aws ec2 create-fleet --region "$region" --type instant \
  --target-capacity-specification TotalTargetCapacity=1,DefaultTargetCapacityType=spot \
  --spot-options AllocationStrategy=capacity-optimized \
  --launch-template-configs "[{\"LaunchTemplateSpecification\": {\"LaunchTemplateId\": \"$template\", \"Version\": \"\$Latest\"}, \"Overrides\": [$spot_overrides]}]" \
  --output json --no-paginate)

instance=$(echo "$response" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['Instances'][0]['InstanceIds'][0] if d.get('Instances') else '')")
if [[ -z $instance ]]; then
  echo "failed to launch any GPU instance: $response" >&2
  aws ec2 delete-launch-template --region "$region" --launch-template-id "$template" >/dev/null || true
  exit 1
fi

instance_type=$(echo "$response" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['Instances'][0]['InstanceType'])")
echo "$instance" | aws s3 cp - "$store/instance.txt" --only-show-errors
echo "$template" | aws s3 cp - "$store/template.txt" --only-show-errors
echo "instance $instance ($instance_type, Spot, template $template) in $region, results in $store, ends $(date -r "$deadline")"
