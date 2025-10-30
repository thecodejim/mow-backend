#!/usr/bin/env bash
# ecr-prune-untagged.sh
# Deletes UNTAGGED images across ALL/selected regions for ALL repositories.
#
# Usage:
#   ./ecr-prune-untagged.sh --profile <aws-profile> [--regions "us-east-1 us-west-2"]
#   DRY_RUN=0 ./ecr-prune-untagged.sh --profile admin-cli-sso
#
# Notes:
# - Defaults to DRY_RUN=1
# - Requires: aws, jq

set -euo pipefail
need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){ echo "Usage: ecr-prune-untagged.sh --profile <name> [--regions \"r1 r2\"]"; exit 1; }

need aws; need jq
PROFILE="${AWS_PROFILE:-}"
REGIONS_OVERRIDE=""
DRY="${DRY_RUN:-1}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "❌ Unexpected: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ --profile required (or set \$AWS_PROFILE)"; usage; }

if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi

TOTAL_DELETED=0
for r in $REGIONS; do
  echo -e "\n🗺️  Region: $r"
  REPOS="$(aws ecr describe-repositories --region "$r" --profile "$PROFILE" --query 'repositories[].repositoryName' --output text 2>/dev/null || true)"
  [[ -n "${REPOS// /}" ]] || { echo "  (no repos)"; continue; }

  for repo in $REPOS; do
    echo "  • Repo: $repo"
    DETAILS="$(aws ecr describe-images --repository-name "$repo" --region "$r" --profile "$PROFILE" --output json)"
    UNTAGGED="$(echo "$DETAILS" | jq -c '[.imageDetails[]? | select((.imageTags//[])|length==0) | {imageDigest:.imageDigest}]')"
    COUNT="$(echo "$UNTAGGED" | jq 'length')"
    if [[ "$COUNT" -eq 0 ]]; then echo "    (no untagged)"; continue; fi
    echo "    → untagged: $COUNT"
    if [[ "$DRY" != "0" ]]; then
      echo "    ↪️  DRY_RUN: would delete $COUNT"
      continue
    fi
    aws ecr batch-delete-image --repository-name "$repo" --image-ids "$UNTAGGED" --region "$r" --profile "$PROFILE" >/dev/null
    TOTAL_DELETED=$((TOTAL_DELETED + COUNT))
    echo "    ✅ deleted $COUNT"
  done
done
echo -e "\n📊 Total untagged images deleted: $TOTAL_DELETED (DRY_RUN=$DRY)"
