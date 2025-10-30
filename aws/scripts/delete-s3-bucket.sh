#!/usr/bin/env bash
# delete-s3-bucket.sh
# Deletes an S3 bucket and all its contents across a given AWS region.
#
# Usage:
#   ./delete-s3-bucket.sh --profile <aws-profile> --region <region> --bucket <bucket-name>
#   DRY_RUN=0 ./delete-s3-bucket.sh --profile admin-cli-sso --region us-east-1 --bucket my-temp-bucket
#
# Notes:
# - Defaults to DRY_RUN=1 (safe mode, preview only).
# - If DRY_RUN=0, will permanently delete all objects and the bucket.
# - Requires `aws` and `jq` to be installed.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage() {
  cat <<'USAGE'
Usage:
  delete-s3-bucket.sh --profile <name> --region <region> --bucket <bucket>

Options:
  --profile <name>   AWS CLI profile name (or use $AWS_PROFILE)
  --region <region>  AWS region (e.g., us-east-1)
  --bucket <name>    Name of the S3 bucket to delete

Environment:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Actually delete bucket and contents

Example:
  ./delete-s3-bucket.sh --profile admin-cli-sso --region us-west-2 --bucket my-logs-bucket
  DRY_RUN=0 ./delete-s3-bucket.sh --profile admin-cli-sso --region us-west-2 --bucket my-logs-bucket
USAGE
  exit 1
}

need aws
need jq

PROFILE="${AWS_PROFILE:-}"
REGION=""
BUCKET=""
DRY="${DRY_RUN:-1}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --region)  REGION="${2-}"; shift 2 ;;
    --bucket)  BUCKET="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "❌ Unknown argument: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ --profile is required (or set \$AWS_PROFILE)."; usage; }
[[ -n "$REGION" ]]  || { echo "❌ --region is required."; usage; }
[[ -n "$BUCKET" ]]  || { echo "❌ --bucket is required."; usage; }

echo "🔎 Target bucket: $BUCKET"
echo "🌎 Region:        $REGION"
echo "👤 Profile:       $PROFILE"
echo "💡 DRY_RUN:       $DRY"

# Check if bucket exists
if ! aws s3api head-bucket --bucket "$BUCKET" --region "$REGION" --profile "$PROFILE" >/dev/null 2>&1; then
  echo "❌ Bucket not found or access denied: $BUCKET"
  exit 1
fi

# List contents
echo "📦 Checking objects in bucket..."
OBJ_COUNT=$(aws s3api list-objects-v2 --bucket "$BUCKET" --region "$REGION" --profile "$PROFILE" --query 'length(Contents)' --output text 2>/dev/null || echo 0)
OBJ_COUNT=${OBJ_COUNT:-0}
echo "   → Found $OBJ_COUNT object(s)"

if [[ "$DRY" != "0" ]]; then
  echo "💡 would delete all objects and the bucket"
  echo "❗️ set DRY_RUN=0 to delete for real"
  exit 0
fi

# Empty bucket (if not empty)
if [[ "$OBJ_COUNT" -gt 0 ]]; then
  echo "🧹 Deleting all objects from $BUCKET..."
  aws s3 rm "s3://$BUCKET" --recursive --region "$REGION" --profile "$PROFILE"
fi

# Delete the bucket
echo "🗑️  Deleting bucket $BUCKET..."
aws s3api delete-bucket --bucket "$BUCKET" --region "$REGION" --profile "$PROFILE"

echo "✅ S3 bucket $BUCKET deleted successfully."
