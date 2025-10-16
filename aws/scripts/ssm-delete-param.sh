#!/usr/bin/env bash
# ssm-delete-param.sh
# Delete a single SSM Parameter Store entry by its full name (path).
# DRY_RUN=1 (default) previews; DRY_RUN=0 performs the deletion.
#
# Usage:
#   ./ssm-delete-param.sh <aws-profile> <region> <name> [--print-tags]
#
# Examples:
#   ./ssm-delete-param.sh admin-cli-sso us-east-1 /mow_3_0/backend/postgres/stage/POSTGRES_DB
#   DRY_RUN=0 ./ssm-delete-param.sh admin-cli-sso us-east-1 /mow_3_0/backend/django/stage/SECRET_KEY --print-tags
#
# Notes:
#   - This deletes the parameter itself; associated tags are removed along with the resource.
#   - No recovery after deletion unless you re-seed the value.

set -euo pipefail

if [[ $# -lt 3 ]]; then
  echo "Usage: $0 <aws-profile> <region> <name> [--print-tags]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

PROFILE="$1"
REGION="$2"
NAME="$3"
shift 3

PRINT_TAGS="false"
while (( "$#" )); do
  case "${1:-}" in
    --print-tags) PRINT_TAGS="true"; shift;;
    -*) echo "❌ Unknown option: $1"; exit 1;;
    *)  echo "❌ Unexpected positional argument: $1"; exit 1;;
  esac
done

DRY="${DRY_RUN:-1}"

[[ -z "$NAME" ]] && { echo "❌ name cannot be empty"; exit 1; }
[[ "$NAME" != /* ]] && echo "⚠️  Parameter names typically start with '/' (got: $NAME)"

echo "🗑️  SSM delete parameter (single)"
echo "  • profile: $PROFILE"
echo "  • region:  $REGION"
echo "  • name:    $NAME"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1 (default): will NOT delete. Set DRY_RUN=0 to actually delete."

# Lookup parameter metadata (exists? type? version? arn?)
ERR_FILE="$(mktemp)"
set +e
PARAM_JSON="$(aws ssm get-parameter \
  --name "$NAME" \
  --profile "$PROFILE" \
  --region "$REGION" \
  --output json 2>"$ERR_FILE")"
STATUS=$?
set -e

if [[ $STATUS -ne 0 ]]; then
  echo "❌ Failed to read parameter (does it exist / permissions?):"
  cat "$ERR_FILE"
  rm -f "$ERR_FILE"
  exit $STATUS
fi
rm -f "$ERR_FILE"

TYPE=$(echo "$PARAM_JSON" | jq -r '.Parameter.Type')
VERSION=$(echo "$PARAM_JSON" | jq -r '.Parameter.Version')
ARN=$(echo "$PARAM_JSON" | jq -r '.Parameter.ARN // "-"')
LMOD=$(echo "$PARAM_JSON" | jq -r '.Parameter.LastModifiedDate // "-"')

echo "🔎 Found:"
echo "  • type:    $TYPE"
echo "  • version: $VERSION"
echo "  • arn:     $ARN"
echo "  • updated: $LMOD"

# Optionally list tag keys
if [[ "$PRINT_TAGS" == "true" ]]; then
  set +e
  TAGS_JSON="$(aws ssm list-tags-for-resource \
    --resource-type Parameter \
    --resource-id "$NAME" \
    --profile "$PROFILE" \
    --region "$REGION" \
    --output json 2>/dev/null)"
  TSTATUS=$?
  set -e
  if [[ $TSTATUS -eq 0 ]]; then
    COUNT=$(echo "$TAGS_JSON" | jq '(.TagList // []) | length')
    if [[ "$COUNT" -gt 0 ]]; then
      echo "🏷️  Tags ($COUNT):"
      echo "$TAGS_JSON" | jq -r '.TagList[] | "  • \(.Key)=\(.Value)"'
    else
      echo "🏷️  Tags: (none)"
    fi
  else
    echo "🏷️  Tags: (failed to fetch; insufficient perms?)"
  fi
fi

if [[ "$DRY" != "0" ]]; then
  echo "↪️  DRY RUN — would delete:"
  echo "    aws ssm delete-parameter --name \"$NAME\" --profile \"$PROFILE\" --region \"$REGION\""
  exit 0
fi

echo "🚀 Deleting..."
set +e
aws ssm delete-parameter --name "$NAME" --profile "$PROFILE" --region "$REGION"
DEL_STATUS=$?
set -e

if [[ $DEL_STATUS -ne 0 ]]; then
  echo "❌ Delete failed (exit $DEL_STATUS)."
  exit $DEL_STATUS
fi

echo "✅ Deleted parameter: $NAME"
