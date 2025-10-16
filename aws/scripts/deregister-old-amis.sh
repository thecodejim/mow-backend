#!/bin/bash
# deregister-old-amis.sh
# Deregisters AMIs you own that are older than N days (default 90), across ALL regions for a given AWS profile.
# Supports DRY_RUN (default = safe) and optional deletion of associated snapshots with DELETE_SNAPSHOTS=1.
#
# Usage:
#   ./deregister-old-amis.sh <aws-profile> [days]
#   DRY_RUN=0 ./deregister-old-amis.sh admin-cli-sso 120
#   DRY_RUN=0 DELETE_SNAPSHOTS=1 ./deregister-old-amis.sh admin-cli-sso 120
#
# Notes:
# - Scans all regions for AMIs you own (owners=self) created before the cutoff.
# - With DRY_RUN=1 (default), it will ONLY list what it would deregister/delete.
# - With DRY_RUN=0, it will perform deregistration and (optionally) snapshot deletions.
# - Requires `jq` for JSON processing.

set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <aws-profile> [days]"
  exit 1
fi

PROFILE="$1"
DAYS="${2:-90}"
DRY="${DRY_RUN:-1}"
DEL_SNAPS="${DELETE_SNAPSHOTS:-0}"

if ! command -v jq >/dev/null 2>&1; then
  echo "❌ jq is required but not installed. Please install jq and retry."
  exit 1
fi

# Compute cutoff date compatible with GNU (Linux) and BSD (macOS) date
if date --version >/dev/null 2>&1; then
  # GNU date
  CUTOFF=$(date -u -d "$DAYS days ago" +"%Y-%m-%dT%H:%M:%SZ")
else
  # BSD/macOS date
  CUTOFF=$(date -u -v-"${DAYS}"d +"%Y-%m-%dT%H:%M:%SZ")
fi

printf "🔎 Scanning for AMIs older than %d days (before %s) using profile: %s\n" "$DAYS" "$CUTOFF" "$PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT deregister or delete snapshots. Set DRY_RUN=0 to actually perform actions."
[[ "$DEL_SNAPS" == "1" ]] && echo "🧹 DELETE_SNAPSHOTS=1: will also remove associated snapshots for each AMI."

# Fetch regions for the given profile
REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text --profile "$PROFILE")

if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

TOTAL_AMIS_FOUND=0
TOTAL_AMIS_DEREG=0
TOTAL_SNAPS_FOUND=0
TOTAL_SNAPS_DELETED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"

  set +e
  AMIS_JSON=$(aws ec2 describe-images \
    --owners self \
    --region "$r" --profile "$PROFILE" \
    --query "Images[?CreationDate<='$CUTOFF'].{Id:ImageId,Name:Name,Created:CreationDate,BDMs:BlockDeviceMappings}" \
    --output json 2>/dev/null)
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT=$(echo "$AMIS_JSON" | jq 'length')
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none older than cutoff)"
    continue
  fi

  TOTAL_AMIS_FOUND=$((TOTAL_AMIS_FOUND + COUNT))

  # Pretty list
  echo "$AMIS_JSON" | jq -r '.[] | "  • \(.Id)  name=\(.Name // "-")  created=\(.Created)"'

  # Iterate AMIs
  for row in $(echo "$AMIS_JSON" | jq -c '.[]'); do
    id=$(echo "$row" | jq -r '.Id')
    name=$(echo "$row" | jq -r '.Name // "-"')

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

    # Handle snapshots if requested
    if [[ "$DEL_SNAPS" == "1" ]]; then
      # Extract snapshot IDs from BDMs (some entries may not have EBS/SnapshotId)
      snaps=$(echo "$row" | jq -r '.BDMs[]?.Ebs?.SnapshotId // empty' | sort -u)
      if [[ -z "${snaps//[[:space:]]/}" ]]; then
        echo "    (no snapshots referenced)"
        continue
      fi

      # Count for summary
      S_COUNT=$(printf "%s\n" "$snaps" | sed '/^$/d' | wc -l | tr -d ' ')
      TOTAL_SNAPS_FOUND=$((TOTAL_SNAPS_FOUND + S_COUNT))

      while read -r sid; do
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
