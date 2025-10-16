#!/bin/bash
# get-ebs-snapshots.sh
# Lists all EBS snapshots you own across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="ebs-snapshots.jsonl"
: > "$OUTPUT_FILE"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ Checking snapshots in $r ..."
  aws ec2 describe-snapshots \
    --owner-ids self \
    --region "$r" \
    --profile "$PROFILE" \
    --query 'Snapshots[].{Region:`'"$r"'`,SnapshotId:SnapshotId,Start:StartTime,VolumeSize:VolumeSize,Description:Description}' \
    --output json \
  | jq -c '.[]' >> "$OUTPUT_FILE"
done

echo "✅ Done. Results saved to $OUTPUT_FILE"
