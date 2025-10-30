#!/usr/bin/env bash
# delete-old-snapshots.sh
# Deletes EBS snapshots owned by you that are older than N days (default 90), across ALL regions.
# Supports DRY_RUN (default = safe), and optional region/days/profile arguments.
#
# Usage:
#   ./delete-old-snapshots.sh --profile admin-cli-sso [--days 120]
#   ./delete-old-snapshots.sh [--days 120]                 # uses $AWS_PROFILE
#   ./delete-old-snapshots.sh --regions "us-east-1 us-west-2" --days 30
#
# Examples:
#   ./delete-old-snapshots.sh --profile admin-cli-sso --days 120
#   AWS_PROFILE=admin-cli-sso ./delete-old-snapshots.sh --days 60
#   DRY_RUN=0 ./delete-old-snapshots.sh --regions "us-east-1 us-west-2" --days 30
#
# Notes:
# - Scans all AWS regions for snapshots you own (owner=self), unless --regions is provided.
# - Only considers snapshots older than the cutoff date (N days).
# - With DRY_RUN=1 (default), it ONLY lists what it would delete.
# - With DRY_RUN=0, it performs deletions.
# - Requires `jq` for JSON parsing and pretty output.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }

usage() {
  cat <<'USAGE'
Usage:
  delete-old-snapshots.sh [--profile <name>] [--days N] [--regions "r1 r2"]

Options:
  --profile <name>               AWS CLI profile name (default: $AWS_PROFILE)
  --days N                       Only delete snapshots older than N days (default: 90)
  --regions "us-east-1 us-west-2"  Limit scan to specific regions (default: all)

Environment:
  DRY_RUN=1 (default)  Dry run (no deletions)
  DRY_RUN=0            Actually delete snapshots

Examples:
  ./delete-old-snapshots.sh --profile admin-cli-sso --days 120
  AWS_PROFILE=admin-cli-sso ./delete-old-snapshots.sh --days 60
  DRY_RUN=0 ./delete-old-snapshots.sh --regions "us-east-1 us-west-2" --days 30
USAGE
  exit 1
}

need aws
need jq

# ---------------- Args ----------------
PROFILE="${AWS_PROFILE:-}"
REGIONS_OVERRIDE=""
DAYS="90"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --days) DAYS="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *)
      echo "❌ Unexpected argument: $1"
      usage
      ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ No profile provided and \$AWS_PROFILE is not set."; usage; }
[[ "$DAYS" =~ ^[0-9]+$ ]] || { echo "❌ Invalid value for --days: $DAYS (must be integer)"; usage; }

DRY="${DRY_RUN:-1}"

# ---------------- Cutoff time ----------------
# Compute cutoff date compatible with macOS (BSD) and Linux (GNU)
if date --version >/dev/null 2>&1; then
  CUTOFF_ISO="$(date -u -d "$DAYS days ago" +"%Y-%m-%dT%H:%M:%SZ")"
else
  CUTOFF_ISO="$(date -u -v-"${DAYS}"d +"%Y-%m-%dT%H:%M:%SZ")"
fi

printf "🔎 Scanning for EBS snapshots older than %d days (before %s) using profile: %s\n" "$DAYS" "$CUTOFF_ISO" "$PROFILE"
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

  set +e
  SNAP_JSON="$(aws ec2 describe-snapshots \
    --owner-ids self \
    --region "$r" \
    --profile "$PROFILE" \
    --query "Snapshots[?StartTime<='$CUTOFF_ISO'].{Id:SnapshotId,Start:StartTime,Size:VolumeSize,Desc:Description}" \
    --output json 2>/dev/null)"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT="$(echo "$SNAP_JSON" | jq 'length')"
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none older than cutoff)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))
  echo "$SNAP_JSON" | jq -r '.[] | "  • \(.Id)  size=\(.Size)GiB  date=\(.Start)  desc=\(.Desc // "-")"'

  echo "$SNAP_JSON" | jq -c '.[]' | while IFS= read -r row; do
    sid="$(echo "$row" | jq -r '.Id')"
    size="$(echo "$row" | jq -r '.Size')"
    start="$(echo "$row" | jq -r '.Start')"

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
