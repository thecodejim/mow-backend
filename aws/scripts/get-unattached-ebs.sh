#!/bin/bash
# get-unattached-ebs.sh
# Lists all unattached EBS volumes (status=available) across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="unattached-ebs-volumes.jsonl"
: > "$OUTPUT_FILE"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ Checking EBS volumes in $r ..."
  aws ec2 describe-volumes \
    --region "$r" \
    --profile "$PROFILE" \
    --filters Name=status,Values=available \
    --query 'Volumes[].{Region:`'"$r"'`,VolumeId:VolumeId,Size:Size,Create:CreateTime}' \
    --output json \
  | jq -c '.[]' >> "$OUTPUT_FILE"
done

echo "✅ Done. Results saved to $OUTPUT_FILE"
