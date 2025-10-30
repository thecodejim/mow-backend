#!/usr/bin/env bash
# delete-ecr-images.sh
# Deletes ECR images in a repository (repo is kept). Filters by age (--days).
#
# Usage:
#   ./delete-ecr-images.sh --profile <aws-profile> --regions "us-east-1 us-west-2" --repository <name> [--days N]
#   DRY_RUN=0 ./delete-ecr-images.sh --profile admin-cli-sso --regions "us-east-1" --repository my-api --days 30

set -euo pipefail
need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  delete-ecr-images.sh --profile <name> --regions "r1 r2" --repository <repo> [--days N]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --regions "r1 r2"  Space-separated list of regions (default: all regions)
  --repository <repo>  ECR repository name (required)
  --days N           Only delete images pushed N+ days ago (older than cutoff)

Env:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Perform deletions
USAGE
  exit 1
}

need aws; need jq

PROFILE="${AWS_PROFILE:-}"
REGIONS_OVERRIDE=""
REPO=""
DAYS=""
DRY="${DRY_RUN:-1}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)    PROFILE="${2-}"; shift 2 ;;
    --regions)    REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --repository) REPO="${2-}"; shift 2 ;;
    --days)       DAYS="${2-}"; shift 2 ;;
    -h|--help)    usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ --profile is required (or set \$AWS_PROFILE)."; usage; }
[[ -n "$REPO"    ]] || { echo "❌ --repository is required."; usage; }
[[ -z "$DAYS" || "$DAYS" =~ ^[0-9]+$ ]] || { echo "❌ --days must be an integer"; usage; }

# Compute cutoff (epoch seconds) if days provided
CUTOFF_JSON="null"
if [[ -n "$DAYS" ]]; then
  if date --version >/dev/null 2>&1; then CUTOFF_JSON="$(date -u -d "$DAYS days ago" +%s)"
  else CUTOFF_JSON="$(date -u -v-"${DAYS}"d +%s)"; fi
fi

# Regions
if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi
[[ -n "${REGIONS:-}" ]] || { echo "❌ No regions available."; exit 1; }

TOTAL_MATCHED=0
TOTAL_DELETED=0

for r in $REGIONS; do
  echo -e "\n🗺️  Region: $r  Repo: $REPO"

  # Ensure repo exists in region
  set +e
  aws ecr describe-repositories --repository-names "$REPO" --region "$r" --profile "$PROFILE" >/dev/null 2>&1
  EXISTS=$?
  set -e
  if [[ $EXISTS -ne 0 ]]; then
    echo "  ⚠️  Repository not found in $r — skipping."
    continue
  fi

  DETAILS="$(aws ecr describe-images --repository-name "$REPO" --region "$r" --profile "$PROFILE" --output json)"

  # Convert pushed time to epoch and filter by cutoff (if provided)
  TO_DELETE="$(
    echo "$DETAILS" \
    | jq -c --argjson cutoff "$CUTOFF_JSON" '
        (.imageDetails // [])
        | map({
            digest: .imageDigest,
            # More robust date parsing - try multiple formats and handle AWS ISO8601 properly
            pushed: (
              if .imagePushedAt then
                (.imagePushedAt |
                  if type == "string" then
                    (try (. | fromdateiso8601) catch (try (. | strptime("%Y-%m-%dT%H:%M:%S.%fZ") | mktime) catch null))
                  elif type == "number" then .
                  else null
                  end
                )
              else null
              end
            ),
            tags: (.imageTags // [])
          })
        # Only include images where we successfully parsed the date
        | map(select(.pushed != null and .pushed > 0))
        # Apply cutoff filter if specified
        | (if $cutoff == null then . else map(select(.pushed <= $cutoff)) end)
        | sort_by(.pushed) # oldest first
      '
  )"

  COUNT="$(echo "$TO_DELETE" | jq 'length')"

  # Get total image count for better reporting
  TOTAL_IMAGES="$(echo "$DETAILS" | jq '(.imageDetails // []) | length')"

  if [[ "$COUNT" -eq 0 ]]; then
    if [[ -n "$DAYS" ]]; then
      echo "  📊 Total images: $TOTAL_IMAGES, older than $DAYS day(s): 0"
    else
      echo "  📊 Total images: $TOTAL_IMAGES, selected for deletion: 0"
    fi
    continue
  fi

  TOTAL_MATCHED=$((TOTAL_MATCHED + COUNT))

  if [[ -n "$DAYS" ]]; then
    echo "  📊 Total images: $TOTAL_IMAGES, older than $DAYS day(s): $COUNT"
  else
    echo "  📊 Total images: $TOTAL_IMAGES, selected for deletion: $COUNT"
  fi

  # Show details of images to be deleted
  echo "$TO_DELETE" | jq -r '.[] | "  • digest=\(.digest[0:12])...  pushed=\(.pushed)  tags=\(.tags | join(",") // "untagged")"'

  if [[ "$DRY" != "0" ]]; then
    echo "  ↪️  DRY_RUN: would delete $COUNT image(s) in $REPO ($r)"
    continue
  fi

  # Batch delete in chunks of up to 100 image IDs
  IDS_JSON="$(echo "$TO_DELETE" | jq -c '[.[] | {imageDigest: .digest}]')"
  idx=0
  while :; do
    BATCH="$(echo "$IDS_JSON" | jq ".[$((idx*100)):(($idx+1)*100)]")"
    [[ "$(echo "$BATCH" | jq 'length')" -gt 0 ]] || break
    aws ecr batch-delete-image \
      --repository-name "$REPO" \
      --image-ids "$(echo "$BATCH" | jq -c '.')" \
      --region "$r" --profile "$PROFILE" >/dev/null
    idx=$((idx+1))
  done

  TOTAL_DELETED=$((TOTAL_DELETED + COUNT))
  echo "  ✅ Deleted $COUNT image(s) in $REPO ($r)"
done

echo -e "\n━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📊 Summary: matched $TOTAL_MATCHED image(s)"
if [[ "$DRY" != "0" ]]; then
  echo "✅ DRY_RUN=1: No deletions performed."
else
  echo "✅ Deleted $TOTAL_DELETED image(s)."
fi
