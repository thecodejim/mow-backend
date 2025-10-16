#!/bin/bash
# get-ebs-volumes-all.sh
# Lists ALL EBS volumes (attached + unattached) across all regions.

set -euo pipefail
if [[ $# -lt 1 ]]; then echo "Usage: $0 <aws-profile>"; exit 1; fi
PROFILE="$1"

OUT="ebs-volumes-all.jsonl"
: > "$OUT"

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")
for r in $REGIONS; do
  echo "→ $r volumes"
  aws ec2 describe-volumes --region "$r" --profile "$PROFILE" \
    --query 'Volumes[].{Region:`'"$r"'`,VolumeId:VolumeId,State:State,Size:Size,Type:VolumeType,Attachments:Attachments,Create:CreateTime,Encrypted:Encrypted,Tags:Tags}' \
    --output json | jq -c '.[]' >> "$OUT"
done
echo "✅ Wrote $OUT"
