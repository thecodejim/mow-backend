#!/usr/bin/env bash
# ssm-seed-from-env.sh
# Read a .env file and, for each entry under a '# service=<name>' block, create/update
# an SSM parameter **and tag it** by delegating to:
#   - ssm-put-and-tag.sh
#   - ssm-put-secure-and-tag.sh
#
# Secrets are marked explicitly (one-shot) with:
#   '# secret=true'  -> applies ONLY to the next key=value line encountered.
#
# Parameter path produced:
#   /<project>/backend/<service>/<environment>/<KEY>
#
# DRY_RUN=1 (default) previews; DRY_RUN=0 applies. DRY_RUN is passed through to child scripts.

set -euo pipefail

if [[ $# -lt 5 ]]; then
  echo "Usage: $0 <aws-profile> <region> <project> <environment> <env-file> [--kms-key-id <alias/arn>] [--service-filter <service>] [--extra-tag-file <file> ...] [--print-keys]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

PROFILE="$1"
REGION="$2"
PROJECT="$3"
ENVIRONMENT="$4"
ENV_FILE="$5"
shift 5

[[ -f "$ENV_FILE" ]] || { echo "❌ env file not found: $ENV_FILE"; exit 1; }

# Options
KMS_KEY_ID="alias/aws/ssm"
SERVICE_FILTER=""
PRINT_KEYS="false"
declare -a EXTRA_TAG_FILES
EXTRA_TAG_FILES=()

while (( "$#" )); do
  case "${1:-}" in
    --kms-key-id)      [[ -n "${2:-}" ]] || { echo "❌ --kms-key-id requires a value"; exit 1; }; KMS_KEY_ID="$2"; shift 2;;
    --service-filter)  [[ -n "${2:-}" ]] || { echo "❌ --service-filter requires a value"; exit 1; }; SERVICE_FILTER="$2"; shift 2;;
    --extra-tag-file)  [[ -n "${2:-}" ]] || { echo "❌ --extra-tag-file requires a filename"; exit 1; }; EXTRA_TAG_FILES+=("$2"); shift 2;;
    --print-keys)      PRINT_KEYS="true"; shift;;
    -*) echo "❌ Unknown option: $1"; exit 1;;
    *)  echo "❌ Unexpected positional argument: $1"; exit 1;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PUT_AND_TAG="${SCRIPT_DIR}/ssm-put-and-tag.sh"
PUT_SECURE_AND_TAG="${SCRIPT_DIR}/ssm-put-secure-and-tag.sh"
[[ -x "$PUT_AND_TAG" ]] || { echo "❌ Missing or non-executable: $PUT_AND_TAG"; exit 1; }
[[ -x "$PUT_SECURE_AND_TAG" ]] || { echo "❌ Missing or non-executable: $PUT_SECURE_AND_TAG"; exit 1; }

DRY="${DRY_RUN:-1}"
echo "🧩 SSM seed from .env (delegate mode)"
echo "  • profile:      $PROFILE"
echo "  • region:       $REGION"
echo "  • project:      $PROJECT"
echo "  • environment:  $ENVIRONMENT"
echo "  • env file:     $ENV_FILE"
echo "  • kms key:      $KMS_KEY_ID"
[[ -n "$SERVICE_FILTER" ]] && echo "  • service filter: $SERVICE_FILTER"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: children will preview only. Set DRY_RUN=0 to apply."

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ROWS="$TMP_DIR/rows.tsv"; : > "$ROWS"

CURRENT_SERVICE=""
SECRET_NEXT="0"

# --- Parse .env robustly (macOS/Bash 3.2 compatible):
# Recognize:
#   - service marker:   ^\s*#\s*service\s*=\s*([A-Za-z0-9_-]+)
#   - secret marker:    ^\s*#\s*secret\s*=\s*true\s*$
#   - key=value:        ^[A-Za-z_][A-Za-z0-9_]*=
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"  # strip CR if present

  # service marker
  if [[ "$line" =~ ^[[:space:]]*\#[[:space:]]*service[[:space:]]*=[[:space:]]*([A-Za-z0-9_-]+) ]]; then
    svc="${BASH_REMATCH[1]}"
    CURRENT_SERVICE="$(echo "$svc" | tr '[:upper:]' '[:lower:]')"
    continue
  fi

  # secret marker (for next kv only)
  if [[ "$line" =~ ^[[:space:]]*\#[[:space:]]*secret[[:space:]]*=[[:space:]]*true[[:space:]]*$ ]]; then
    SECRET_NEXT="1"
    continue
  fi

  # Ignore comments and blanks
  [[ -z "${line// }" ]] && continue
  [[ "$line" =~ ^[[:space:]]*# ]] && continue

  # Must be within a service block
  [[ -z "$CURRENT_SERVICE" ]] && continue
  if [[ -n "$SERVICE_FILTER" && "$CURRENT_SERVICE" != "$SERVICE_FILTER" ]]; then
    # Not our selected service; do not consume SECRET_NEXT
    continue
  fi

  # key=value
  if [[ "$line" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
    key="${line%%=*}"
    val="${line#*=}"

    # Strip matching surrounding quotes only (keep inner content verbatim)
    if [[ "$val" =~ ^\".*\"$ ]]; then
      val="${val:1:${#val}-2}"
    elif [[ "$val" =~ ^\'.*\'$ ]]; then
      val="${val:1:${#val}-2}"
    fi

    secure="$SECRET_NEXT"
    SECRET_NEXT="0"  # consume the one-shot flag

    printf "%s\t%s\t%s\t%s\n" "$CURRENT_SERVICE" "$key" "$val" "$secure" >> "$ROWS"
  fi
done < "$ENV_FILE"

TOTAL=$(wc -l < "$ROWS" | tr -d '[:space:]')
if [[ "$TOTAL" -eq 0 ]]; then
  echo "ℹ️  No key=value pairs found under any '# service=<name>' blocks."
  exit 0
fi
echo "📦 Parsed $TOTAL entries"

APPLIED=0
FAILED=0
LAST_SERVICE=""
NAME_TAG_PROJECT="${PROJECT//_/-}"

# Sorted by service to group
sort -k1,1 "$ROWS" | while IFS=$'\t' read -r SERVICE KEY VALUE SECURE; do
  if [[ "$SERVICE" != "$LAST_SERVICE" ]]; then
    NAME_TAG="${NAME_TAG_PROJECT}-backend-${SERVICE}-${ENVIRONMENT}"
    TAG_ARGS=(-f "aws/tags/backend/base.json")
    [[ -f "aws/tags/backend/${SERVICE}.json" ]] && TAG_ARGS+=(-f "aws/tags/backend/${SERVICE}.json")
    [[ -f "aws/tags/backend/${ENVIRONMENT}.json" ]] && TAG_ARGS+=(-f "aws/tags/backend/${ENVIRONMENT}.json")
    if (( ${#EXTRA_TAG_FILES[@]} > 0 )); then
      for xf in "${EXTRA_TAG_FILES[@]}"; do TAG_ARGS+=(-f "$xf"); done
    fi

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "🧭 Service: $SERVICE"
    echo "   Name tag: $NAME_TAG"
    echo "   Tag layers:"
    for a in "${TAG_ARGS[@]}"; do [[ "$a" == "-f" ]] && continue; echo "     • $a"; done
    [[ "$PRINT_KEYS" == "true" ]] && echo "   (keys will be printed by child scripts)"

    LAST_SERVICE="$SERVICE"
  fi

  PARAM_PATH="/${PROJECT}/backend/${SERVICE}/${ENVIRONMENT}/${KEY}"

  if [[ "$SECURE" == "1" ]]; then
    CMD=("$PUT_SECURE_AND_TAG" "$PROFILE" "$REGION" "$PARAM_PATH" "$VALUE" "--key-id" "$KMS_KEY_ID")
  else
    CMD=("$PUT_AND_TAG"        "$PROFILE" "$REGION" "$PARAM_PATH" "$VALUE")
  fi
  CMD+=("${TAG_ARGS[@]}" "--name" "$NAME_TAG")
  [[ "$PRINT_KEYS" == "true" ]] && CMD+=("--print-keys")

  if [[ "$DRY" != "0" ]]; then
    echo "↪️  DRY RUN — would run:"
    printf '    %q ' DRY_RUN=1 "${CMD[@]}"; echo
    continue
  fi

  echo "🚀 Running:"
  printf '    %q ' DRY_RUN=0 "${CMD[@]}"; echo
  set +e
  DRY_RUN=0 "${CMD[@]}"
  STATUS=$?
  set -e
  if [[ $STATUS -eq 0 ]]; then
    APPLIED=$((APPLIED + 1))
  else
    echo "  ❌ Failed (exit $STATUS) for $PARAM_PATH"
    FAILED=$((FAILED + 1))
  fi
done

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📊 Summary:"
echo "   env vars processed: $TOTAL"
if [[ "$DRY" != "0" ]]; then
  echo "   DRY RUN: preview only (no writes/tags executed)"
else
  echo "   operations OK: $APPLIED   failed: $FAILED"
fi
