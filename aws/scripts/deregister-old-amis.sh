#!/usr/bin/env bash
# deregister-old-amis.sh
# Deregisters AMIs you own that are older than N days (default 90), across ALL or selected regions.
# Supports DRY_RUN (default = safe). Optionally delete associated snapshots with DELETE_SNAPSHOTS=1.
#
# Usage:
#   ./deregister-old-amis.sh --profile admin-cli-sso [--days 120] [--regions "us-east-1 us-west-2"]
#   ./deregister-old-amis.sh [--days 120] [--regions "..."]   # uses $AWS_PROFILE
#
# Examples:
#   ./deregister-old-amis.sh --profile admin-cli-sso --days 120
#   DRY_RUN=0 ./deregister-old-amis.sh --profile admin-cli-sso --regions "us-east-1 us-west-2" --days 90
#   DRY_RUN=0 DELETE_SNAPSHOTS=1 ./deregister-old-amis.sh --profile admin-cli-sso --days 180
#
# Notes:
# - Scans regions for AMIs you own (owners=self) created before the cutoff.
# - With DRY_RUN=1 (default), it ONLY lists what it would deregister/delete.
# - With DRY_RUN=0, it performs deregistration and (optionally) snapshot deletions.
# - Requires `jq` for JSON processing.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage() {
  cat <<'USAGE'
Usage:
  deregister-old-amis.sh [--profile <name>] [--days N] [--regions "r1 r2"]

Options:
  --profile <name>                 AWS CLI profile (default: $AWS_PROFILE)
  --days N                         Only deregister AMIs older than N days (default: 90)
  --regions "us-east-1 us-west-2"  Limit scan to specific regions (default: all regions)

Environment:
  DRY_RUN=1 (default)              Dry run (no changes)
  DRY_RUN=0                        Actually deregister/delete
  DELETE_SNAPSHOTS=1               Also delete snapshots referenced by the AMIs' block device mappings

Examples:
  ./deregister-old-amis.sh --profile admin-cli-sso --days 120
  DRY_RUN=0 ./deregister-old-amis.sh --profile admin-cli-sso --regions "us-east-1 us-west-2" --days 90
  DRY_RUN=0 DELETE_SNAPSHOTS=1 ./deregister-old-amis.sh --profile admin-cli-sso --days 180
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
    --days)    DAYS="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ No profile provided and \$AWS_PROFILE is not set."; usage; }
[[ "$DAYS" =~ ^[0-9]+$ ]] || { echo "❌ Invalid --days value: $DAYS (must be integer)"; usage; }

DRY="${DRY_RUN:-1}"
DEL_SNAPS="${DELETE_SNAPSHOTS:-0}"

# ---------------- Cutoff ----------------
if date --version >/dev/null 2>&1; then
  CUTOFF="$(date -u -d "$DAYS days ago" +"%Y-%m-%dT%H:%M:%SZ")"
else
  CUTOFF="$(date -u -v-"${DAYS}"d +"%Y-%m-%dT%H:%M:%SZ")"
fi

printf "🔎 Scanning for AMIs older than %d days (before %s) using profile: %s\n" "$DAYS" "$CUTOFF" "$PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: will NOT deregister or delete snapshots. Set DRY_RUN=0 to perform actions."
[[ "$DEL_SNAPS" == "1" ]] && echo "🧹 DELETE_SNAPSHOTS=1: will also attempt to delete associated snapshots."

# ---------------- Regions ----------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi
[[ -n "${REGIONS:-}" ]] || { echo "❌ No regions returned or profile inaccessible: $PROFILE"; exit 1; }

# ---------------- Work ----------------
TOTAL_AMIS_FOUND=0
TOTAL_AMIS_DEREG=0
TOTAL_SNAPS_FOUND=0
TOTAL_SNAPS_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"

  set +e
  AMIS_JSON="$(aws ec2 describe-images \
    --owners self \
    --region "$r" --profile "$PROFILE" \
    --query "Images[?CreationDate<='$CUTOFF'].{Id:ImageId,Name:Name,Created:CreationDate,BDMs:BlockDeviceMappings}" \
    --output json 2>/dev/null)"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions/connectivity)."
    continue
  fi

  COUNT="$(echo "$AMIS_JSON" | jq 'length')"
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none older than cutoff)"
    continue
  fi
  TOTAL_AMIS_FOUND=$((TOTAL_AMIS_FOUND + COUNT))

  echo "$AMIS_JSON" | jq -r '.[] | "  • \(.Id)  name=\(.Name // "-")  created=\(.Created)"'

  echo "$AMIS_JSON" | jq -c '.[]' | while IFS= read -r row; do
    id="$(echo "$row" | jq -r '.Id')"
    name="$(echo "$row" | jq -r '.Name // "-"')"

    if [[ "$DRY" != "0" ]]; then
      echo "  ↪️  would deregister $id (name=$name)"
    else
      echo "  🗑️  deregistering $id (name=$name)"
      set +e
      aws ec2 deregister-image --image-id "$id" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
      D_STATUS=$?
      set -e
      if [[ $D_STATUS -eq 0 ]]; then
        TOTAL_AMIS_DEREG=$((TOTAL_AMIS_DEREG + 1))
      else
        echo "  ⚠️  Failed to deregister $id — continuing."
      fi
    fi

    if [[ "$DEL_SNAPS" == "1" ]]; then
      snaps="$(echo "$row" | jq -r '.BDMs[]?.Ebs?.SnapshotId // empty' | sort -u)"
      if [[ -z "${snaps//[[:space:]]/}" ]]; then
        echo "    (no snapshots referenced)"
        continue
      fi

      S_COUNT="$(printf "%s\n" "$snaps" | sed '/^$/d' | wc -l | tr -d ' ')"
      TOTAL_SNAPS_FOUND=$((TOTAL_SNAPS_FOUND + S_COUNT))

      while IFS= read -r sid; do
        [[ -z "$sid" ]] && continue
        if [[ "$DRY" != "0" ]]; then
          echo "    ↪️  would delete snapshot $sid"
          continue
        fi
        echo "    🗑️  deleting snapshot $sid"
        set +e
        aws ec2 delete-snapshot --snapshot-id "$sid" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
        S_STATUS=$?
        set -e
        if [[ $S_STATUS -eq 0 ]]; then
          TOTAL_SNAPS_DELETED=$((TOTAL_SNAPS_DELETED + 1))
        else
          echo "    ⚠️  Failed to delete snapshot $sid — continuing."
        fi
      done <<< "$snaps"
    fi
  done
done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d AMI(s) older than %d days across regions.\n" "$TOTAL_AMIS_FOUND" "$DAYS"
if [[ "$DEL_SNAPS" == "1" ]]; then
  printf "   • Referenced snapshots found: %d\n" "$TOTAL_SNAPS_FOUND"
fi
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No changes performed. Re-run with DRY_RUN=0 to actually deregister/delete."
else
  printf "✅ Deregistered %d AMI(s).\n" "$TOTAL_AMIS_DEREG"
  if [[ "$DEL_SNAPS" == "1" ]]; then
    printf "✅ Deleted %d snapshot(s).\n" "$TOTAL_SNAPS_DELETED"
  fi
fi
