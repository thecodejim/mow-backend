#!/bin/bash
# get-unused-sgs.sh
# Finds security groups not attached to any network interface.

set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="unused-security-groups.txt"
: > "$OUTPUT_FILE"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ Checking SGs in $r ..."
  USED=$(aws ec2 describe-network-interfaces \
    --region "$r" \
    --profile "$PROFILE" \
    --query 'NetworkInterfaces[].Groups[].GroupId' \
    --output text | tr '\t' '\n' | sort -u)

  ALL=$(aws ec2 describe-security-groups \
    --region "$r" \
    --profile "$PROFILE" \
    --query 'SecurityGroups[].GroupId' \
    --output text | tr '\t' '\n' | sort -u)

  UNUSED=$(comm -13 <(echo "$USED") <(echo "$ALL") || true)

  if [[ -n "$UNUSED" ]]; then
    echo "Region $r:" >> "$OUTPUT_FILE"
    echo "$UNUSED" >> "$OUTPUT_FILE"
    echo >> "$OUTPUT_FILE"
  fi
done

echo "✅ Done. Results saved to $OUTPUT_FILE"
