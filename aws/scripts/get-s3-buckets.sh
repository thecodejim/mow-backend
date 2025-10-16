#!/bin/bash
# get-s3-buckets.sh
# Lists all S3 buckets (global) and resolves each bucket's region.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

OUT="s3-buckets.jsonl"
: > "$OUT"

echo "→ Listing buckets (global)..."
BUCKETS_JSON=$(aws s3api list-buckets --profile "$PROFILE" --output json)
echo "$BUCKETS_JSON" | jq -c '.Buckets[]' | while read -r b; do
  NAME=$(echo "$b" | jq -r '.Name')
  CREATED=$(echo "$b" | jq -r '.CreationDate')

  # get-bucket-location returns null or "us-east-1" (legacy empty => us-east-1)
  LOC=$(aws s3api get-bucket-location --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null | jq -r '.LocationConstraint')
  REGION=${LOC:-us-east-1}
  if [[ "$REGION" == "EU" ]]; then REGION="eu-west-1"; fi  # legacy value

  jq -n -c --arg name "$NAME" --arg created "$CREATED" --arg region "$REGION" \
    '{Name:$name, Created:$created, Region:$region}' >> "$OUT"
  echo "  - $NAME ($REGION)"
done

echo "✅ Wrote $OUT"
