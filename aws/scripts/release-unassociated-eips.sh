#!/usr/bin/env bash
# release-unassociated-eips.sh
# Releases UNASSOCIATED (not attached) Elastic IPs across ALL or selected regions.
# Supports DRY_RUN (default = safe) similar to delete-ec2-instance.sh style.
#
# Usage:
#   ./release-unassociated-eips.sh --profile admin-cli-sso
#   ./release-unassociated-eips.sh --profile admin-cli-sso --regions "us-east-1 us-west-2"
#   ./release-unassociated-eips.sh                 # uses $AWS_PROFILE
#   DRY_RUN=0 ./release-unassociated-eips.sh --profile admin-cli-sso
#
# Notes:
# - Scans regions from `aws ec2 describe-regions` unless --regions is provided.
# - Prints a summary per region before attempting release.
# - With DRY_RUN=1 (default), it ONLY lists what it would release.
# - With DRY_RUN=0, it performs releases.
# - Requires `jq` for JSON handling.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage() {
  cat <<'USAGE'
Usage:
  release-unassociated-eips.sh [--profile <name>] [--regions "r1 r2"]

Options:
  --profile <name>                 AWS CLI profile (default: $AWS_PROFILE)
  --regions "us-east-1 us-west-2"  Limit scan to specific regions (default: all regions)

Environment:
  DRY_RUN=1 (default)  Dry run (no releases)
  DRY_RUN=0            Actually release EIPs

Examples:
  ./release-unassociated-eips.sh --profile admin-cli-sso
  ./release-unassociated-eips.sh --profile admin-cli-sso --regions "us-east-1 us-west-2"
  AWS_PROFILE=admin-cli-sso DRY_RUN=0 ./release-unassociated-eips.sh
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

echo "🔎 Scanning for UNASSOCIATED Elastic IPs using profile: $PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT release. Set DRY_RUN=0 to actually release."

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
TOTAL_RELEASED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"
  set +e
  EIP_JSON="$(aws ec2 describe-addresses \
    --region "$r" --profile "$PROFILE" \
    --query 'Addresses[?AssociationId==null].{AllocationId:AllocationId,PublicIp:PublicIp,Domain:Domain,NetworkBorderGroup:NetworkBorderGroup}' \
    --output json 2>/dev/null)"
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT="$(echo "$EIP_JSON" | jq 'length')"
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  echo "$EIP_JSON" | jq -r '.[] | "  • AllocationId=\(.AllocationId)  IP=\(.PublicIp)  Domain=\(.Domain)  BorderGroup=\(.NetworkBorderGroup)"'

  echo "$EIP_JSON" | jq -c '.[]' | while IFS= read -r row; do
    alloc="$(echo "$row" | jq -r '.AllocationId')"
    ip="$(echo "$row" | jq -r '.PublicIp')"

    if [[ "$DRY" != "0" ]]; then
      echo "  ↪️  would release $alloc (IP=$ip)"
      continue
    fi

    echo "  🗑️  releasing $alloc (IP=$ip)"
    set +e
    aws ec2 release-address --allocation-id "$alloc" --region "$r" --profile "$PROFILE" \
      --output text --query 'AllocationId' >/dev/null 2>&1
    REL_STATUS=$?
    set -e

    if [[ $REL_STATUS -eq 0 ]]; then
      TOTAL_RELEASED=$((TOTAL_RELEASED + 1))
    else
      echo "  ⚠️  Failed to release $alloc — continuing."
    fi
  done
done

printf "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n"
printf "📊 Summary: found %d unassociated EIP(s) across regions.\n" "$TOTAL_FOUND"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No releases performed. Re-run with DRY_RUN=0 to actually release."
else
  printf "✅ Releases initiated for %d EIP(s).\n" "$TOTAL_RELEASED"
fi
