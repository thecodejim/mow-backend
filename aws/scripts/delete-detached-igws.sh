#!/usr/bin/env bash
# delete-detached-igws.sh
# Deletes Internet Gateways (IGWs) that have NO VPC attachments across ALL or selected regions.
# Supports DRY_RUN (default = safe) similar to the other scripts in this toolkit.
#
# Usage:
#   ./delete-detached-igws.sh --profile admin-cli-sso
#   ./delete-detached-igws.sh --profile admin-cli-sso --regions "us-east-1 us-west-2"
#   ./delete-detached-igws.sh                 # uses $AWS_PROFILE
#   DRY_RUN=0 ./delete-detached-igws.sh --profile admin-cli-sso
#
# Notes:
# - Scans regions from `aws ec2 describe-regions` unless --regions is provided.
# - Only IGWs with zero attachments are candidates for deletion.
# - With DRY_RUN=1 (default), it ONLY lists what it would delete.
# - With DRY_RUN=0, it performs deletions.
# - Requires `jq` for pretty-printing JSON details.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage() {
  cat <<'USAGE'
Usage:
  delete-detached-igws.sh [--profile <name>] [--regions "r1 r2"]

Options:
  --profile <name>                 AWS CLI profile (default: $AWS_PROFILE)
  --regions "us-east-1 us-west-2"  Limit scan to specific regions (default: all regions)

Environment:
  DRY_RUN=1 (default)  Dry run (no deletions)
  DRY_RUN=0            Actually delete detached IGWs

Examples:
  ./delete-detached-igws.sh --profile admin-cli-sso
  ./delete-detached-igws.sh --profile admin-cli-sso --regions "us-east-1 us-west-2"
  AWS_PROFILE=admin-cli-sso DRY_RUN=0 ./delete-detached-igws.sh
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

echo "🔎 Scanning for DETACHED Internet Gateways using profile: $PROFILE"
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
  IGW_JSON="$(aws ec2 describe-internet-gateways \
    --region "$r" --profile "$PROFILE" \
    --query 'InternetGateways[?length(Attachments)==`0`].{Id:InternetGatewayId,Name:Tags[?Key==`Name`]|[0].Value}' \
    --output json 2>/dev/null)"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT="$(echo "$IGW_JSON" | jq 'length')"
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  echo "$IGW_JSON" | jq -r '.[] | "  • \(.Id)  name=\(.Name // "-")"'

  echo "$IGW_JSON" | jq -c '.[]' | while IFS= read -r row; do
    igw="$(echo "$row" | jq -r '.Id')"
    name="$(echo "$row" | jq -r '.Name // "-"')"

    if [[ "$DRY" != "0" ]]; then
      echo "  ↪️  would delete $igw (name=$name)"
      continue
    fi

    echo "  🗑️  deleting $igw (name=$name)"
    set +e
    aws ec2 delete-internet-gateway --internet-gateway-id "$igw" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
    DEL_STATUS=$?
    set -e

    if [[ $DEL_STATUS -eq 0 ]]; then
      TOTAL_DELETED=$((TOTAL_DELETED + 1))
    else
      echo "  ⚠️  Failed to delete $igw — continuing."
    fi
  done
done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d detached internet gateway(s) across regions.\n" "$TOTAL_FOUND"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No deletions performed. Re-run with DRY_RUN=0 to actually delete."
else
  printf "✅ Deletions initiated for %d internet gateway(s).\n" "$TOTAL_DELETED"
fi
