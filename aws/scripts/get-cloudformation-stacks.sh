#!/bin/bash
# get-cloudformation-stacks.sh
# Lists CloudFormation stacks across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

OUT="cloudformation-stacks.jsonl"
: > "$OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ $r CloudFormation stacks"
  aws cloudformation describe-stacks --region "$r" --profile "$PROFILE" \
    --query 'Stacks[].{Region:`'"$r"'`,Name:StackName,Status:StackStatus,Create:CreationTime,Update:LastUpdatedTime,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$OUT"
done

echo "✅ Wrote $OUT"
