#!/bin/bash
# delete-unattached-ebs.sh
# Deletes UNATTACHED (status=available) EBS volumes across ALL regions for a given AWS profile.
# Supports DRY_RUN (default = safe) similar to delete-ec2-instance.sh style.
#
# Usage:
#   ./delete-unattached-ebs.sh <aws-profile>
#   DRY_RUN=0 ./delete-unattached-ebs.sh admin-cli-sso
#
# Notes:
# - Scans all regions returned by `aws ec2 describe-regions` for the provided profile.
# - Prints a summary of volumes found per region before attempting deletion.
# - With DRY_RUN=1 (default), it will ONLY list what it would delete.
# - With DRY_RUN=0, it will perform deletions.
# - Requires `jq` for pretty-printing JSON details.

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile>"
  exit 1
fi

PROFILE="$1"
DRY="${DRY_RUN:-1}"

if ! command -v jq >/dev/null 2>&1; then
  echo "❌ jq is required but not installed. Please install jq and retry."
  exit 1
fi

echo "🔎 Scanning for UNATTACHED EBS volumes (status=available) in ALL regions using profile: $PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Set DRY_RUN=0 to actually delete."

# Fetch regions for the given profile
REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text --profile "$PROFILE")

if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

TOTAL_FOUND=0
TOTAL_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"
  # Collect available volumes with some metadata for nicer display
  # Fields: Id, Size (GiB), AZ, Created, Name tag
  set +e
  VOL_JSON=$(aws ec2 describe-volumes \
    --region "$r" --profile "$PROFILE" \
    --filters Name=status,Values=available \
    --query 'Volumes[].{Id:VolumeId,Size:Size,AZ:AvailabilityZone,Created:CreateTime,Name:Tags[?Key==`Name`]|[0].Value}' \
    --output json 2>/dev/null)
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT=$(echo "$VOL_JSON" | jq 'length')
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  echo "$VOL_JSON" | jq '.[]' | while read -r _; do :; done > /dev/null  # no-op to ensure well-formed JSON

  # Pretty list
  echo "$VOL_JSON" | jq -r '.[] | "  • \(.Id)  size=\(.Size)GiB  az=\(.AZ)  created=\(.Created)  name=\(.Name // "-")"'

  # Delete or simulate
  for row in $(echo "$VOL_JSON" | jq -c '.[]'); do
    id=$(echo "$row" | jq -r '.Id')
    size=$(echo "$row" | jq -r '.Size')
    az=$(echo "$row" | jq -r '.AZ')
    if [[ "$DRY" != "0" ]]; then
      echo "  ↪️  would delete $id (size=${size}GiB, az=$az)"
      continue
    fi

    echo "  🗑️  deleting $id (size=${size}GiB, az=$az)"
    set +e
    aws ec2 delete-volume --volume-id "$id" --region "$r" --profile "$PROFILE" \
      --output text --query 'VolumeId' >/dev/null 2>&1
    DEL_STATUS=$?
    set -e

    if [[ $DEL_STATUS -eq 0 ]]; then
      TOTAL_DELETED=$((TOTAL_DELETED + 1))
    else
      echo "  ⚠️  Failed to delete $id — continuing."
    fi
  done

done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d unattached volume(s) across regions.\n" "$TOTAL_FOUND"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No deletions performed. Re-run with DRY_RUN=0 to actually delete."
else
  printf "✅ Deletions initiated for %d volume(s).\n" "$TOTAL_DELETED"
fi
