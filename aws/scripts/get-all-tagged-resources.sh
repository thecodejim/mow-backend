#!/bin/bash
# get-all-tagged-resources.sh
# Collects all taggable AWS resources across all regions into a JSONL file.
# Usage:
#   ./get-all-tagged-resources.sh <aws-profile>
#
# Example:
#   ./get-all-tagged-resources.sh admin-cli-sso

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="all-tagged-resources.jsonl"

echo "Using AWS profile: $PROFILE"
echo "Initializing output file: $OUTPUT_FILE"
: > "$OUTPUT_FILE"   # safely create/clear file

echo "Fetching list of AWS regions..."
REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text \
  --profile "$PROFILE")

echo "Scanning resources across regions..."
for r in $REGIONS; do
  echo "→ Scanning $r ..."
  aws resourcegroupstaggingapi get-resources \
    --region "$r" \
    --output json \
    --profile "$PROFILE" \
  | jq -c --arg region "$r" '.ResourceTagMappingList[] | {Region:$region, ARN:.ResourceARN, Tags:.Tags}' \
  >> "$OUTPUT_FILE"
done

echo
echo "✅ Done. Results saved to $OUTPUT_FILE"
