#!/bin/bash
# get-ec2-instances.sh
# Lists all EC2 instances across all regions with key details.
# Usage:
#   ./get-ec2-instances.sh <aws-profile>

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="ec2-instances.jsonl"

echo "Using AWS profile: $PROFILE"
echo "Initializing $OUTPUT_FILE"
: > "$OUTPUT_FILE"

REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text \
  --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ Checking EC2 instances in $r ..."
  aws ec2 describe-instances \
    --region "$r" \
    --profile "$PROFILE" \
    --query 'Reservations[].Instances[].{Region:`'"$r"'`,Id:InstanceId,State:State.Name,Type:InstanceType,Launch:LaunchTime,Name:Tags[?Key==`Name`]|[0].Value,PublicIp:PublicIpAddress}' \
    --output json \
  | jq -c '.[]' >> "$OUTPUT_FILE"
done

echo
echo "✅ Done. Results saved to $OUTPUT_FILE"
