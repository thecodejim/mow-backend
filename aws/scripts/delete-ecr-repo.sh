#!/usr/bin/env bash
# delete-ecr-repo.sh
# Deletes an ECR repository. Optionally delete all contained images with --force-images 1.
#
# Usage:
#   ./delete-ecr-repo.sh --profile <aws-profile> --region <region> --repository <name> [--force-images 1]
#   DRY_RUN=0 ./delete-ecr-repo.sh --profile admin-cli-sso --region us-east-1 --repository my-api --force-images 1
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to apply.
# - --force-images 1 uses `aws ecr delete-repository --force` under the hood.

set -euo pipefail
need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  delete-ecr-repo.sh --profile <name> --region <region> --repository <repo> [--force-images 1]

Options:
  --profile <name>     AWS CLI profile (default: $AWS_PROFILE)
  --region <region>    Region
  --repository <repo>  Repository name
  --force-images 1     Force delete even if repo contains images

Env:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Perform deletion
USAGE
  exit 1
}

need aws; need jq
PROFILE="${AWS_PROFILE:-}"
REGION=""
REPO=""
FORCE="0"
DRY="${DRY_RUN:-1}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile) PROFILE="${2-}"; shift 2 ;;
    --region)  REGION="${2-}"; shift 2 ;;
    --repository) REPO="${2-}"; shift 2 ;;
    --force-images) FORCE="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "❌ Unexpected: $1"; usage ;;
  esac
done

[[ -n "$PROFILE" ]] || { echo "❌ --profile required (or set \$AWS_PROFILE)."; usage; }
[[ -n "$REGION"  ]] || { echo "❌ --region is required."; usage; }
[[ -n "$REPO"    ]] || { echo "❌ --repository is required."; usage; }

echo "🗑️  Delete ECR repository: $REPO  Region: $REGION  Profile: $PROFILE  ForceImages:$FORCE  DRY_RUN:$DRY"

# Existence check
set +e
aws ecr describe-repositories --repository-names "$REPO" --region "$REGION" --profile "$PROFILE" >/dev/null 2>&1
EXISTS=$?
set -e
[[ $EXISTS -eq 0 ]] || { echo "❌ Repository not found or access denied."; exit 1; }

if [[ "$DRY" != "0" ]]; then
  echo "↪️ would delete repository '$REPO' (force=$FORCE)"
  echo "✅ DRY_RUN=1: No deletions performed."
  exit 0
fi

if [[ "$FORCE" == "1" ]]; then
  aws ecr delete-repository --repository-name "$REPO" --region "$REGION" --profile "$PROFILE" --force >/dev/null
else
  aws ecr delete-repository --repository-name "$REPO" --region "$REGION" --profile "$PROFILE" >/dev/null
fi

echo "✅ Repository '$REPO' deleted."
