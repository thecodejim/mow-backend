#!/usr/bin/env bash
# delete-unused-sgs.sh
# Deletes UNUSED security groups (not attached to any ENI) across ALL or selected regions.
# Supports DRY_RUN (default = safe), with explicit --profile / --regions flags.
#
# Usage:
#   ./delete-unused-sgs.sh --profile admin-cli-sso
#   ./delete-unused-sgs.sh --profile admin-cli-sso --regions "us-east-1 us-west-2"
#   ./delete-unused-sgs.sh                 # uses $AWS_PROFILE
#   DRY_RUN=0 ./delete-unused-sgs.sh --profile admin-cli-sso
#
# Notes:
# - Excludes any group whose name contains "default".
# - Determines usage by enumerating security groups attached to ENIs, then subtracts from all SGs.
# - With DRY_RUN=1 (default), it will ONLY list what it would delete.
# - With DRY_RUN=0, it will perform deletions.
# - Requires `jq` for pretty-printing JSON details.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage() {
  cat <<'USAGE'
Usage:
  delete-unused-sgs.sh [--profile <name>] [--regions "r1 r2"]

Options:
  --profile <name>                 AWS CLI profile (default: $AWS_PROFILE)
  --regions "us-east-1 us-west-2"  Limit scan to specific regions (default: all regions)

Environment:
  DRY_RUN=1 (default)  Dry run (no deletions)
  DRY_RUN=0            Actually delete unused security groups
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
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ No profile provided and \$AWS_PROFILE is not set."; usage; }
DRY="${DRY_RUN:-1}"

echo "🔎 Scanning for UNUSED security groups (excluding 'default') using profile: $PROFILE"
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

  # Gather USED SG IDs from all ENIs (may be empty)
  set +e
  USED="$(aws ec2 describe-network-interfaces \
    --region "$r" --profile "$PROFILE" \
    --query 'NetworkInterfaces[].Groups[].GroupId' \
    --output text 2>/dev/null | tr '\t' '\n' | sort -u)"
  STATUS_USED=$?

  # Gather ALL non-default SG IDs
  ALL="$(aws ec2 describe-security-groups \
    --region "$r" --profile "$PROFILE" \
    --query 'SecurityGroups[?!contains(GroupName, `default`)].GroupId' \
    --output text 2>/dev/null | tr '\t' '\n' | sort -u)"
  STATUS_ALL=$?
  set -e

  if [[ $STATUS_USED -ne 0 || $STATUS_ALL -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  # Compute UNUSED = ALL - USED
  set +e
  UNUSED="$(comm -23 <(printf "%s\n" $ALL | sort -u) <(printf "%s\n" $USED | sort -u) 2>/dev/null)"
  set -e

  if [[ -z "${UNUSED//[[:space:]]/}" ]]; then
    echo "  (none)"
    continue
  fi

  COUNT=0
  while read -r sg; do
    [[ -z "$sg" ]] && continue
    COUNT=$((COUNT + 1))

    INFO="$(aws ec2 describe-security-groups \
      --group-ids "$sg" \
      --region "$r" --profile "$PROFILE" \
      --query 'SecurityGroups[0].{Name:GroupName,VpcId:VpcId,Desc:Description}' \
      --output json 2>/dev/null || echo '{}')"
    NAME="$(echo "$INFO" | jq -r '.Name // "-"')"
    VPC="$(echo "$INFO" | jq -r '.VpcId // "-"')"
    DESC="$(echo "$INFO" | jq -r '.Desc // "-"')"

    echo "  • $sg  name=$NAME  vpc=$VPC"

    if [[ "$DRY" != "0" ]]; then
      echo "    ↪️  would delete $sg (name=$NAME)"
      continue
    fi

    echo "    🗑️  deleting $sg"
    set +e
    aws ec2 delete-security-group --group-id "$sg" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
    DEL_STATUS=$?
    set -e

    if [[ $DEL_STATUS -eq 0 ]]; then
      TOTAL_DELETED=$((TOTAL_DELETED + 1))
    else
      echo "    ⚠️  Failed to delete $sg — possibly in use or dependency exists."
    fi
  done < <(printf "%s\n" "$UNUSED")

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))
done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d unused security group(s) across regions.\n" "$TOTAL_FOUND"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No deletions performed. Re-run with DRY_RUN=0 to actually delete."
else
  printf "✅ Deletions initiated for %d security group(s).\n" "$TOTAL_DELETED"
fi
