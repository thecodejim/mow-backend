#!/bin/bash
# release-unassociated-eips.sh
# Releases UNASSOCIATED (not attached to any instance) Elastic IPs across ALL regions for a given AWS profile.
# Supports DRY_RUN (default = safe) similar to delete-ec2-instance.sh style.
#
# Usage:
#   ./release-unassociated-eips.sh <aws-profile>
#   DRY_RUN=0 ./release-unassociated-eips.sh admin-cli-sso
#
# Notes:
# - Scans all regions returned by `aws ec2 describe-regions` for the provided profile.
# - Prints a summary of unassociated EIPs found per region before attempting release.
# - With DRY_RUN=1 (default), it will ONLY list what it would release.
# - With DRY_RUN=0, it will perform the releases.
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

echo "🔎 Scanning for UNASSOCIATED Elastic IPs in ALL regions using profile: $PROFILE"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT release. Set DRY_RUN=0 to actually release."

# Fetch regions for the given profile
REGIONS=$(aws ec2 describe-regions \
  --query "Regions[].RegionName" \
  --output text --profile "$PROFILE")

if [[ -z "${REGIONS:-}" ]]; then
  echo "❌ No regions returned or profile inaccessible: $PROFILE"
  exit 1
fi

TOTAL_FOUND=0
TOTAL_RELEASED=0

for r in $REGIONS; do
  printf "\n🗺️  Region: %s\n" "$r"
  # Collect unassociated EIPs with metadata
  set +e
  EIP_JSON=$(aws ec2 describe-addresses \
    --region "$r" --profile "$PROFILE" \
    --query 'Addresses[?AssociationId==null].{AllocationId:AllocationId,PublicIp:PublicIp,Domain:Domain,NetworkBorderGroup:NetworkBorderGroup}' \
    --output json 2>/dev/null)
  STATUS=$?
  set -e

  if [[ $STATUS -ne 0 ]]; then
    echo "  ⚠️  Skipping region due to error (permissions or connectivity)."
    continue
  fi

  COUNT=$(echo "$EIP_JSON" | jq 'length')
  if [[ "$COUNT" -eq 0 ]]; then
    echo "  (none)"
    continue
  fi

  TOTAL_FOUND=$((TOTAL_FOUND + COUNT))

  # Pretty list
  echo "$EIP_JSON" | jq -r '.[] | "  • AllocationId=\(.AllocationId)  IP=\(.PublicIp)  Domain=\(.Domain)  BorderGroup=\(.NetworkBorderGroup)"'

  # Release or simulate
  for row in $(echo "$EIP_JSON" | jq -c '.[]'); do
    alloc=$(echo "$row" | jq -r '.AllocationId')
    ip=$(echo "$row" | jq -r '.PublicIp')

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
