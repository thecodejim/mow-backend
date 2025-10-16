#!/bin/bash
# get-unassociated-eips.sh
# Lists all Elastic IPs not attached to any instance.

set -euo pipefail
if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
OUTPUT_FILE="unassociated-eips.jsonl"
: > "$OUTPUT_FILE"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")

for r in $REGIONS; do
  echo "→ Checking Elastic IPs in $r ..."
  aws ec2 describe-addresses \
    --region "$r" \
    --profile "$PROFILE" \
    --query 'Addresses[?AssociationId==null].{Region:`'"$r"'`,PublicIp:PublicIp,AllocationId:AllocationId}' \
    --output json \
  | jq -c '.[]' >> "$OUTPUT_FILE"
done

echo "✅ Done. Results saved to $OUTPUT_FILE"
