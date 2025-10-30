#!/usr/bin/env bash
# ssm-delete-param.sh
# Delete a single SSM Parameter Store entry by its full name (path).
#
# Notes:
# - Defaults to DRY_RUN=1. Use DRY_RUN=0 to delete.
# - Uses ambient AWS creds unless --profile is provided (or $AWS_PROFILE is set).
#
# Usage:
#   ./ssm-delete-param.sh \
#     --region <region> \
#     --name <ssm-path> \
#     [--profile <aws-profile>] \
#     [--print-tags 1]
#
# Examples:
#   ./ssm-delete-param.sh --region us-east-1 --name /mow/backend/postgres/stage/POSTGRES_DB
#   DRY_RUN=0 ./ssm-delete-param.sh --profile admin-cli-sso --region us-east-1 --name /mow/backend/django/stage/SECRET_KEY --print-tags 1
#
# Env:
#   DRY_RUN=1 (default)  Preview only
#   DRY_RUN=0            Perform deletion

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  ssm-delete-param.sh --region <region> --name <ssm-path> [--profile <name>] [--print-tags 1]

Options:
  --profile <name>   AWS CLI profile (default: $AWS_PROFILE)
  --region <region>  AWS region (required)
  --name <path>      Full SSM parameter name (required)
  --print-tags 1     Show existing tags before deletion
  -h, --help         Show this help

Env:
  DRY_RUN=1 (default)  Preview only
  DRY_RUN=0            Perform deletion
USAGE
  exit 1
}

need aws; need jq

# Inputs / defaults
PROFILE="${AWS_PROFILE:-}"
REGION=""
NAME=""
PRINT_TAGS="0"
DRY="${DRY_RUN:-1}"

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)    PROFILE="${2-}"; shift 2 ;;
    --region)     REGION="${2-}"; shift 2 ;;
    --name)       NAME="${2-}"; shift 2 ;;
    --print-tags) PRINT_TAGS="${2-1}"; shift 2 ;;
    -h|--help)    usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

# Validation
[[ -n "$REGION" ]] || { echo "❌ --region is required."; usage; }
[[ -n "$NAME"   ]] || { echo "❌ --name is required."; usage; }
[[ "$NAME" != /* ]] && echo "⚠️  Parameter names usually start with '/' (got: $NAME)"

echo "🗑️  SSM delete parameter"
echo "  • profile: ${PROFILE:-<default>}"
echo "  • region:  $REGION"
echo "  • name:    $NAME"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to delete."

# ------- Read parameter metadata (existence check)
if [[ -n "$PROFILE" ]]; then
  GET_CMD=(aws --profile "$PROFILE" ssm get-parameter --name "$NAME" --region "$REGION" --output json)
else
  GET_CMD=(aws ssm get-parameter --name "$NAME" --region "$REGION" --output json)
fi

ERR_FILE="$(mktemp)"
set +e
PARAM_JSON="$("${GET_CMD[@]}" 2>"$ERR_FILE")"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to read parameter (does it exist / permissions?):"
  cat "$ERR_FILE"
  rm -f "$ERR_FILE"
  exit $STATUS
fi
rm -f "$ERR_FILE"

TYPE=$(jq -r '.Parameter.Type' <<<"$PARAM_JSON")
VERSION=$(jq -r '.Parameter.Version' <<<"$PARAM_JSON")
ARN=$(jq -r '.Parameter.ARN // "-"' <<<"$PARAM_JSON")
LMOD=$(jq -r '.Parameter.LastModifiedDate // "-"' <<<"$PARAM_JSON")

echo "🔎 Found:"
echo "  • type:    $TYPE"
echo "  • version: $VERSION"
echo "  • arn:     $ARN"
echo "  • updated: $LMOD"

# ------- Optional: list tag keys/values
if [[ "$PRINT_TAGS" == "1" ]]; then
  if [[ -n "$PROFILE" ]]; then
    TAG_CMD=(aws --profile "$PROFILE" ssm list-tags-for-resource --resource-type Parameter --resource-id "$NAME" --region "$REGION" --output json)
  else
    TAG_CMD=(aws ssm list-tags-for-resource --resource-type Parameter --resource-id "$NAME" --region "$REGION" --output json)
  fi
  set +e
  TAGS_JSON="$("${TAG_CMD[@]}" 2>/dev/null)"
  TSTATUS=$?
  set -e
  if [[ $TSTATUS -eq 0 ]]; then
    COUNT=$(jq '(.TagList // []) | length' <<<"$TAGS_JSON")
    if [[ "$COUNT" -gt 0 ]]; then
      echo "🏷️  Tags ($COUNT):"
      jq -r '.TagList[] | "  • \(.Key)=\(.Value)"' <<<"$TAGS_JSON"
    else
      echo "🏷️  Tags: (none)"
    fi
  else
    echo "🏷️  Tags: (failed to fetch; insufficient perms?)"
  fi
fi

# ------- DRY preview
if [[ "$DRY" != "0" ]]; then
  if [[ -n "$PROFILE" ]]; then
    PREVIEW=(aws --profile "$PROFILE" ssm delete-parameter --name "$NAME" --region "$REGION")
  else
    PREVIEW=(aws ssm delete-parameter --name "$NAME" --region "$REGION")
  fi
  echo "↪️  DRY RUN — would delete:"
  printf '    %q ' "${PREVIEW[@]}"; echo
  exit 0
fi

# ------- Delete
echo "🚀 Deleting..."
if [[ -n "$PROFILE" ]]; then
  DEL_CMD=(aws --profile "$PROFILE" ssm delete-parameter --name "$NAME" --region "$REGION")
else
  DEL_CMD=(aws ssm delete-parameter --name "$NAME" --region "$REGION")
fi

set +e
"${DEL_CMD[@]}"
DEL_STATUS=$?
set -e

if [[ $DEL_STATUS -ne 0 ]]; then
  echo "❌ Delete failed (exit $DEL_STATUS)."
  exit $DEL_STATUS
fi

echo "✅ Deleted parameter: $NAME"
