#!/bin/bash
# Starts one Spot GPU box that runs the jobs put in s3://BUCKET/half/RUN/jobs
# (see box.sh). Run it again with the same RUN to replace a reclaimed box.
#
# Usage: AWS_PROFILE=jclegg scripts/bigpolish/training/launch.sh RUN HOURS
set -euo pipefail
run=$1 hours=$2
region=us-east-1
here=$(cd "$(dirname "$0")" && pwd)
account=$(aws sts get-caller-identity --query Account --output text)
store=s3://simplepolish-training-$region-$account/half/$run
deadline=$(( $(date +%s) + hours * 3600 ))
user_data=$(sed -e "s|__STORE__|$store|" -e "s|__DEADLINE__|$deadline|" "$here/box.sh" | base64 | tr -d '\n')
image=$(aws ssm get-parameter --region $region --query Parameter.Value --output text \
  --name /aws/service/deeplearning/ami/x86_64/oss-nvidia-driver-gpu-pytorch-2.7-ubuntu-22.04/latest/ami-id)
template=$(aws ec2 create-launch-template --region $region --launch-template-name "simplepolish-half-$run-$deadline" \
  --query LaunchTemplate.LaunchTemplateId --output text --launch-template-data "{
    \"ImageId\": \"$image\", \"UserData\": \"$user_data\",
    \"IamInstanceProfile\": {\"Name\": \"allow-s3-access\"},
    \"InstanceInitiatedShutdownBehavior\": \"terminate\",
    \"BlockDeviceMappings\": [{\"DeviceName\": \"/dev/sda1\", \"Ebs\": {\"VolumeSize\": 150, \"VolumeType\": \"gp3\", \"DeleteOnTermination\": true}}],
    \"TagSpecifications\": [{\"ResourceType\": \"instance\", \"Tags\": [{\"Key\": \"Name\", \"Value\": \"simplepolish-half-$run\"}]}]
  }")
overrides=""
for subnet in $(aws ec2 describe-subnets --region $region --filters Name=default-for-az,Values=true --query 'Subnets[].SubnetId' --output text); do
  for type in ${TYPES:-g6.2xlarge g5.2xlarge}; do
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
echo "store: $store"
