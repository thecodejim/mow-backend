#!/usr/bin/env bash
# ssm-seed-from-env.sh
#
# Reads a .env file and, for each entry under a `# service=<name>` block, creates/updates
# corresponding SSM parameters — tagging each via delegated scripts:
#   - ssm-put-and-tag.sh
#   - ssm-put-secure-and-tag.sh
#
# Secrets are marked one-shot with:
#     # secret=true
# which applies ONLY to the next `KEY=VALUE` entry encountered.
#
# Parameter path written:
#     /<project>/backend/<service>/<environment>/<KEY>
#
# Tag layering:
#   - aws/tags/backend/base.json
#   - aws/tags/backend/<service>.json        (if present)
#   - aws/tags/backend/<environment>.json    (if present)
#   - any --extra-tag-file <file> entries
#
# DRY_RUN=1 (default) previews actions.
# DRY_RUN=0 applies changes and tags.
#
# Usage:
#   ./ssm-seed-from-env.sh \
#     --profile <aws-profile> \
#     --region <region> \
#     --project <project> \
#     --environment <environment> \
#     --env-file <path>
#
#   DRY_RUN=0 ./ssm-seed-from-env.sh \
#     --profile admin-cli-sso \
#     --region us-east-1 \
#     --project myproj \
#     --environment staging \
#     --env-file backend.env
#
# Options:
#   --profile <name>        AWS CLI profile (default: $AWS_PROFILE)
#   --region <region>       AWS region (required)
#   --project <slug>        Project name used for SSM path (required)
#   --environment <env>     Environment name used for SSM path (required)
#   --env-file <path>       .env file to parse (required)
#   --kms-key-id <alias>    KMS key for secure parameters (default: alias/aws/ssm)
#   --service-filter <svc>  Only process one service block
#   --extra-tag-file <f>    Add an additional JSON tag layer (repeatable)
#   --print-keys 1          Ask child scripts to also print processed keys
#
# Env Vars:
#   AWS_PROFILE             Default profile if --profile omitted
#   DRY_RUN=1 (default)     Preview only
#   DRY_RUN=0               Apply SSM writes + tagging
#
# Notes:
# - Lines must be inside `# service=<name>` blocks to be used.
# - Secrets apply only to the NEXT key=value when marked via `# secret=true`.
# - Automatically strips matching surrounding single/double quotes in values.
# - Child scripts must be executable in the same directory.

set -euo pipefail

need(){ command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }
usage(){
  cat <<'USAGE'
Usage:
  ssm-seed-from-env.sh \
    --region <region> \
    --project <project> \
    --environment <env> \
    --env-file <path> \
    [--profile <aws-profile>] \
    [--kms-key-id <alias/arn>] \
    [--service-filter <service>] \
    [--extra-tag-file <file> ...] \
    [--print-keys 1]

Options:
  --profile <name>        AWS CLI profile (default: $AWS_PROFILE)
  --region <region>       AWS region (required)
  --project <project>     Project slug used in SSM path (required)
  --environment <env>     Environment used in SSM path (required)
  --env-file <path>       .env file to parse (required)
  --kms-key-id <id>       KMS key for SecureString (default: alias/aws/ssm)
  --service-filter <svc>  Only process a single service block
  --extra-tag-file <f>    Additional JSON tag layers (repeatable)
  --print-keys 1          Ask child scripts to echo keys (for visibility)
  -h, --help              Show this help

Env:
  AWS_PROFILE             Default profile if --profile is omitted
  DRY_RUN=1 (default)     Preview only (no writes)
  DRY_RUN=0               Apply changes

Behavior:
  - Looks for '# service=<name>' and '# secret=true' markers in the .env file.
  - Writes parameters to: /<project>/backend/<service>/<environment>/<KEY>
  - Delegates to ssm-put-and-tag.sh / ssm-put-secure-and-tag.sh in this script's directory.
  - Adds tag layers from:
      aws/tags/backend/base.json
      aws/tags/backend/<service>.json          (if present)
      aws/tags/backend/<environment>.json      (if present)
      any --extra-tag-file provided             (repeatable)
USAGE
  exit 1
}

need aws
need jq

# --- Defaults / inputs
PROFILE="${AWS_PROFILE:-}"
REGION=""
PROJECT=""
ENVIRONMENT=""
ENV_FILE=""
KMS_KEY_ID="alias/aws/ssm"
SERVICE_FILTER=""
PRINT_KEYS="0"
declare -a EXTRA_TAG_FILES
EXTRA_TAG_FILES=()

DRY="${DRY_RUN:-1}"

# --- Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)        PROFILE="${2-}"; shift 2 ;;
    --region)         REGION="${2-}"; shift 2 ;;
    --project)        PROJECT="${2-}"; shift 2 ;;
    --environment)    ENVIRONMENT="${2-}"; shift 2 ;;
    --env-file)       ENV_FILE="${2-}"; shift 2 ;;
    --kms-key-id)     KMS_KEY_ID="${2-}"; shift 2 ;;
    --service-filter) SERVICE_FILTER="${2-}"; shift 2 ;;
    --extra-tag-file) [[ -n "${2-}" ]] || { echo "❌ --extra-tag-file requires a filename"; usage; }
                      EXTRA_TAG_FILES+=("$2"); shift 2 ;;
    --print-keys)
                      # Accept either "--print-keys" (no value) or "--print-keys 1/0"
                      if [[ -z "${2-}" || "${2:0:1}" == "-" ]]; then
                        PRINT_KEYS="1"; shift 1
                      else
                        PRINT_KEYS="${2}"; shift 2
                      fi
                      ;;
    -h|--help)        usage ;;
    *) echo "❌ Unexpected argument: $1"; usage ;;
  esac
done

# --- Validation
[[ -n "$PROFILE"    ]] || { echo "❌ --profile is required (or set \$AWS_PROFILE)."; usage; }
[[ -n "$REGION"     ]] || { echo "❌ --region is required."; usage; }
[[ -n "$PROJECT"    ]] || { echo "❌ --project is required."; usage; }
[[ -n "$ENVIRONMENT" ]] || { echo "❌ --environment is required."; usage; }
[[ -n "$ENV_FILE"   ]] || { echo "❌ --env-file is required."; usage; }
[[ -f "$ENV_FILE"   ]] || { echo "❌ env file not found: $ENV_FILE"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PUT_AND_TAG="${SCRIPT_DIR}/ssm-put-and-tag.sh"
PUT_SECURE_AND_TAG="${SCRIPT_DIR}/ssm-put-secure-and-tag.sh"
[[ -x "$PUT_AND_TAG"        ]] || { echo "❌ Missing or non-executable: $PUT_AND_TAG"; exit 1; }
[[ -x "$PUT_SECURE_AND_TAG" ]] || { echo "❌ Missing or non-executable: $PUT_SECURE_AND_TAG"; exit 1; }

# --- Banner
echo "🧩 SSM seed from .env (delegate mode)"
echo "  • profile:       $PROFILE"
echo "  • region:        $REGION"
echo "  • project:       $PROJECT"
echo "  • environment:   $ENVIRONMENT"
echo "  • env file:      $ENV_FILE"
echo "  • kms key:       $KMS_KEY_ID"
[[ -n "$SERVICE_FILTER" ]] && echo "  • service filter: $SERVICE_FILTER"
[[ "$DRY" != "0" ]] && echo "💡 DRY_RUN=1: preview only. Set DRY_RUN=0 to apply."
[[ "$PRINT_KEYS" == "1" ]] && echo "💡 Keys will be printed by child scripts."

# --- Temp workspace
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
ROWS="$TMP_DIR/rows.tsv"; : > "$ROWS"

CURRENT_SERVICE=""
SECRET_NEXT="0"

# --- Parse .env (macOS/Bash 3.2 compatible)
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

# We'll iterate in the same shell to keep counters accurate.
# (Avoid pipe subshell by using process substitution.)
while IFS=$'\t' read -r SERVICE KEY VALUE SECURE; do
  if [[ "$SERVICE" != "$LAST_SERVICE" ]]; then
    # (Name tag is now dynamic per key; nothing to compute at service level.)
    TAG_ARGS=(-f "aws/tags/backend/base.json")
    [[ -f "aws/tags/backend/${SERVICE}.json" ]] && TAG_ARGS+=(-f "aws/tags/backend/${SERVICE}.json")
    [[ -f "aws/tags/backend/${ENVIRONMENT}.json" ]] && TAG_ARGS+=(-f "aws/tags/backend/${ENVIRONMENT}.json")
    if (( ${#EXTRA_TAG_FILES[@]} > 0 )); then
      for xf in "${EXTRA_TAG_FILES[@]}"; do TAG_ARGS+=(-f "$xf"); done
    fi

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "🧭 Service: $SERVICE"
    # (No static name tag preview; computed per key now.)
    echo "   Tag layers:"
    for a in "${TAG_ARGS[@]}"; do [[ "$a" == "-f" ]] && continue; echo "     • $a"; done
    [[ "$PRINT_KEYS" == "1" ]] && echo "   (keys will be printed by child scripts)"

    LAST_SERVICE="$SERVICE"
  fi

  PARAM_PATH="/${PROJECT}/backend/${SERVICE}/${ENVIRONMENT}/${KEY}"

  # --- Dynamic name tag from full SSM param path:
  #     /a/b/c/d/E -> a-b-c-d-E
  NAME_TAG="$(echo "${PARAM_PATH#/}" | tr '/' '-')"

  if [[ "$SECURE" == "1" ]]; then
    CMD=("$PUT_SECURE_AND_TAG"
         --region "$REGION"
         --param-name "$PARAM_PATH"
         --value "$VALUE"
         --key-id "$KMS_KEY_ID")
  else
    CMD=("$PUT_AND_TAG"
         --region "$REGION"
         --param-name "$PARAM_PATH"
         --value "$VALUE")
  fi

  # Optional profile for child scripts
  [[ -n "$PROFILE" ]] && CMD+=(--profile "$PROFILE")

  # Tag layers and dynamic per-key name tag
  CMD+=("${TAG_ARGS[@]}" --name-tag "$NAME_TAG")

  # Optional print-keys flag requires a value
  [[ "$PRINT_KEYS" == "1" ]] && CMD+=(--print-keys 1)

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
done < <(sort -k1,1 "$ROWS")

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "📊 Summary:"
echo "   env vars processed: $TOTAL"
if [[ "$DRY" != "0" ]]; then
  echo "   DRY RUN: preview only (no writes/tags executed)"
else
  echo "   operations OK: $APPLIED   failed: $FAILED"
fi
