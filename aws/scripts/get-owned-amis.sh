#!/bin/bash
# get-owned-amis.sh
# Lists private AMIs you own across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="owned-amis.jsonl"
: > "$OUTPUT_FILE"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ Checking AMIs in $r ..."
  aws ec2 describe-images \
    --owners self \
    --region "$r" \
    --profile "$PROFILE" \
    --query 'Images[].{Region:`'"$r"'`,ImageId:ImageId,Name:Name,Create:CreationDate,Public:Public}' \
    --output json \
  | jq -c '.[]' >> "$OUTPUT_FILE"
done

echo "✅ Done. Results saved to $OUTPUT_FILE"
