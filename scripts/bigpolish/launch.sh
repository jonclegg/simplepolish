#!/bin/bash
# Starts one Spot GPU box that scores each candidate model on the Big Polish
# test cases (see box.sh). Results land in s3://BUCKET/bigpolish/RUN/out.
#
# Usage: AWS_PROFILE=jclegg scripts/bigpolish/launch.sh RUN HOURS CASES_DIR NAME=GGUF_URL...
set -euo pipefail
run=$1 hours=$2 cases_dir=$3
shift 3
region=us-east-1
here=$(cd "$(dirname "$0")" && pwd)
account=$(aws sts get-caller-identity --query Account --output text)
store=s3://simplepolish-training-$region-$account/bigpolish/$run
deadline=$(( $(date +%s) + hours * 3600 ))

aws s3 cp "$here/evaluate.py" "$store/code/evaluate.py" --only-show-errors
aws s3 cp "$here/prompt.txt" "$store/code/prompt.txt" --only-show-errors
aws s3 sync "$cases_dir" "$store/code/cases" --only-show-errors

# Escaped for sed: model URLs may contain & or |.
models=$(printf '%s' "$*" | sed -e 's/[&|\\]/\\&/g')
user_data=$(sed -e "s|__STORE__|$store|" -e "s|__DEADLINE__|$deadline|" \
  -e "s|__LLAMA_TAG__|${LLAMA_TAG:-b13468}|" -e "s|__MODELS__|$models|" "$here/box.sh" | base64 | tr -d '\n')
image=$(aws ssm get-parameter --region $region --query Parameter.Value --output text \
  --name /aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-24.04/latest/ami-id)
template=$(aws ec2 create-launch-template --region $region --launch-template-name "simplepolish-bigpolish-$run-$deadline" \
  --query LaunchTemplate.LaunchTemplateId --output text --launch-template-data "{
    \"ImageId\": \"$image\", \"UserData\": \"$user_data\",
    \"IamInstanceProfile\": {\"Name\": \"allow-s3-access\"},
    \"InstanceInitiatedShutdownBehavior\": \"terminate\",
    \"BlockDeviceMappings\": [{\"DeviceName\": \"/dev/sda1\", \"Ebs\": {\"VolumeSize\": 150, \"VolumeType\": \"gp3\", \"DeleteOnTermination\": true}}],
    \"TagSpecifications\": [{\"ResourceType\": \"instance\", \"Tags\": [{\"Key\": \"Name\", \"Value\": \"simplepolish-bigpolish-$run\"}]}]
  }")
overrides=""
for subnet in $(aws ec2 describe-subnets --region $region --filters Name=default-for-az,Values=true --query 'Subnets[].SubnetId' --output text); do
  for type in ${TYPES:-g6e.xlarge g6e.2xlarge g5.2xlarge g6.2xlarge g5.xlarge g6.xlarge}; do
    overrides="$overrides{\"InstanceType\": \"$type\", \"SubnetId\": \"$subnet\"},"
  done
done
response=$(aws ec2 create-fleet --region $region --type instant \
  --target-capacity-specification TotalTargetCapacity=1,DefaultTargetCapacityType=spot \
  --spot-options AllocationStrategy=price-capacity-optimized \
  --launch-template-configs "[{\"LaunchTemplateSpecification\": {\"LaunchTemplateId\": \"$template\", \"Version\": \"\$Latest\"}, \"Overrides\": [${overrides%,}]}]" \
  --output json)
aws ec2 delete-launch-template --region $region --launch-template-id "$template" > /dev/null
echo "$response" | python3 -c "
import sys, json
fleet = json.load(sys.stdin)
if not fleet.get('Instances'):
    sys.exit(f'no Spot box launched: {fleet.get(\"Errors\")}')
instance = fleet['Instances'][0]
print(instance['InstanceIds'][0], instance['InstanceType'])"
echo "results: $store/out"
