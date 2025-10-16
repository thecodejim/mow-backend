#!/bin/bash
# delete-old-snapshots.sh
# Deletes EBS snapshots owned by you that are older than N days (default 90), across ALL regions for a given AWS profile.
# Supports DRY_RUN (default = safe) similar to delete-ec2-instance.sh style.
#
# Usage:
#   ./delete-old-snapshots.sh <aws-profile> [days]
#   DRY_RUN=0 ./delete-old-snapshots.sh admin-cli-sso 120
#
# Notes:
# - Scans all AWS regions for snapshots you own (owner=self).
# - Only considers snapshots older than the given cutoff date.
# - With DRY_RUN=1 (default), it will ONLY list what it would delete.
# - With DRY_RUN=0, it will perform deletions.
# - Requires `jq` for pretty-printing JSON details.

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile> [days]"
  exit 1
fi

PROFILE="$1"
DAYS="${2:-90}"
DRY="${DRY_RUN:-1}"

if ! command -v jq >/dev/null 2>&1; then
  echo "❌ jq is required but not installed. Please install jq and retry."
  exit 1
fi

# Compute cutoff date compatible with macOS (BSD) and Linux (GNU)
if date --version >/dev/null 2>&1; then
  # GNU date
  CUTOFF_ISO=$(date -u -d "$DAYS days ago" +"%Y-%m-%dT%H:%M:%SZ")
else
  # BSD/macOS date
  CUTOFF_ISO=$(date -u -v-"${DAYS}"d +"%Y-%m-%dT%H:%M:%SZ")
fi

printf "🔎 Scanning for EBS snapshots older than %d days (before %s) using profile: %s\n" "$DAYS" "$CUTOFF_ISO" "$PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Set DRY_RUN=0 to actually delete."

REGIONS=$(aws ec2 describe-regions --query "Regions[].RegionName" --output text --profile "$PROFILE")
if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

TOTAL_FOUND=0
TOTAL_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"

  set +e
  SNAP_JSON=$(aws ec2 describe-snapshots \
    --owner-ids self \
    --region "$r" \
    --profile "$PROFILE" \
    --query "Snapshots[?StartTime<='$CUTOFF_ISO'].{Id:SnapshotId,Start:StartTime,Size:VolumeSize,Desc:Description}" \
    --output json 2>/dev/null)
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT=$(echo "$SNAP_JSON" | jq 'length')
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none older than cutoff)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  echo "$SNAP_JSON" | jq -r '.[] | "  • \(.Id)  size=\(.Size)GiB  date=\(.Start)  desc=\(.Desc // "-")"'

  for row in $(echo "$SNAP_JSON" | jq -c '.[]'); do
    sid=$(echo "$row" | jq -r '.Id')
    size=$(echo "$row" | jq -r '.Size')
    start=$(echo "$row" | jq -r '.Start')

    if [[ "$DRY" != "0" ]]; then
      echo "  ↪️  would delete $sid (size=${size}GiB, date=$start)"
      continue
    fi

    echo "  🗑️  deleting $sid (size=${size}GiB, date=$start)"
    set +e
    aws ec2 delete-snapshot --snapshot-id "$sid" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
    DEL_STATUS=$?
    set -e

    if [[ $DEL_STATUS -eq 0 ]]; then
      TOTAL_DELETED=$((TOTAL_DELETED + 1))
    else
      echo "  ⚠️  Failed to delete $sid — continuing."
    fi
  done
done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d old snapshot(s) across regions (older than %d days).\n" "$TOTAL_FOUND" "$DAYS"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No deletions performed. Re-run with DRY_RUN=0 to actually delete."
else
  printf "✅ Deletions initiated for %d snapshot(s).\n" "$TOTAL_DELETED"
fi
