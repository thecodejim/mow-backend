#!/usr/bin/env bash
# delete-unattached-ebs.sh
# Deletes UNATTACHED (status=available) EBS volumes across ALL regions for a given AWS profile.
# Supports DRY_RUN (default = safe) similar to delete-ec2-instance.sh style.
#
# Usage:
#   ./delete-unattached-ebs.sh --profile admin-cli-sso
#   ./delete-unattached-ebs.sh                       # uses $AWS_PROFILE
#   DRY_RUN=0 ./delete-unattached-ebs.sh --profile admin-cli-sso
#   DRY_RUN=0 ./delete-unattached-ebs.sh --regions "us-east-1 us-west-2"
#
# Notes:
# - Scans all regions returned by `aws ec2 describe-regions` for the provided profile (unless --regions is used).
# - Prints a summary of volumes found per region before attempting deletion.
# - With DRY_RUN=1 (default), it will ONLY list what it would delete.
# - With DRY_RUN=0, it will perform deletions.
# - Requires `jq` for pretty-printing JSON details.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage() {
  cat <<'USAGE'
Usage:
  delete-unattached-ebs.sh [--profile <name>] [--regions "r1 r2"]

Options:
  --profile <name>               AWS CLI profile name (default: $AWS_PROFILE)
  --regions "us-east-1 us-west-2"  Limit scan to specific regions (default: all)

Environment:
  DRY_RUN=1 (default)  Dry run (no deletions)
  DRY_RUN=0            Actually delete volumes

Examples:
  ./delete-unattached-ebs.sh --profile admin-cli-sso
  AWS_PROFILE=admin-cli-sso ./delete-unattached-ebs.sh
  DRY_RUN=0 ./delete-unattached-ebs.sh --regions "us-east-1 us-west-2"
USAGE
  exit 1
}

need aws
need jq

# ---------------- Args ----------------
PROFILE="${AWS_PROFILE:-}"
REGIONS_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *)
      echo "❌ Unexpected argument: $1"
      usage
      ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ No profile provided and \$AWS_PROFILE is not set."; usage; }
DRY="${DRY_RUN:-1}"

echo "🔎 Scanning for UNATTACHED EBS volumes (status=available) using profile: $PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Set DRY_RUN=0 to actually delete."

# ---------------- Regions ----------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi

if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

# ---------------- Work ----------------
TOTAL_FOUND=0
TOTAL_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"

  # Collect available volumes with metadata
  set +e
  VOL_JSON="$(aws ec2 describe-volumes \
    --region "$r" --profile "$PROFILE" \
    --filters Name=status,Values=available \
    --query 'Volumes[].{Id:VolumeId,Size:Size,AZ:AvailabilityZone,Created:CreateTime,Name:Tags[?Key==`Name`]|[0].Value}' \
    --output json 2>/dev/null)"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT="$(echo "$VOL_JSON" | jq 'length')"
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  echo "$VOL_JSON" | jq -r '.[] | "  • \(.Id)  size=\(.Size)GiB  az=\(.AZ)  created=\(.Created)  name=\(.Name // "-")"'

  echo "$VOL_JSON" | jq -c '.[]' | while IFS= read -r row; do
    id="$(echo "$row" | jq -r '.Id')"
    size="$(echo "$row" | jq -r '.Size')"
    az="$(echo "$row" | jq -r '.AZ')"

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
