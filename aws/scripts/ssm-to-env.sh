#!/usr/bin/env bash
# ssm-to-env.sh
# Fetch SSM Parameter Store values under a project's backend path and write a Docker-compatible .env file.
#
# Reads ALL services for a given project+environment:
#   SSM path shape:  /<project>/backend/<service>/<environment>/<KEY>
#
# Usage:
#   ./ssm-to-env.sh <aws-profile|-> <region> <project> <environment> <out-file> [--service <name>] [--no-decrypt]
#
# Examples:
#   # On EC2 (instance role): pass "-" to skip --profile
#   ./ssm-to-env.sh - us-east-1 mow_3_0 stage /opt/app/.env
#
#   # From CI (named profile), include only one service:
#   ./ssm-to-env.sh admin-cli-sso us-east-1 mow_3_0 prod ./out.env --service django
#
# Notes:
#   - Writes groups as blocks, prefixed with "# service=<name>" just like your source .env.
#   - If duplicate KEYs appear across services, the LAST one written wins. A warning will be shown.
#   - Uses pagination with --next-token. Requires aws + jq.
#   - By default decrypts SecureString values; use --no-decrypt to skip decryption.
#   - Multiline values are flattened to a single line with literal "\n" so .env stays valid.

set -euo pipefail

if [[ $# -lt 5 ]]; then
  echo "Usage: $0 <aws-profile|-> <region> <project> <environment> <out-file> [--service <name>] [--no-decrypt]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq
need sed
need awk

PROFILE="$1"; REGION="$2"; PROJECT="$3"; ENVIRONMENT="$4"; OUT_FILE="$5"
shift 5

SERVICE_FILTER=""
WITH_DECRYPT="--with-decryption"

while (( "$#" )); do
  case "${1:-}" in
    --service)
      [[ -n "${2:-}" ]] || { echo "❌ --service requires a name"; exit 1; }
      SERVICE_FILTER="$(echo "$2" | tr '[:upper:]' '[:lower:]')"
      shift 2;;
    --no-decrypt)
      WITH_DECRYPT=""
      shift;;
    -*)
      echo "❌ Unknown option: $1"; exit 1;;
    *)
      echo "❌ Unexpected positional argument: $1"; exit 1;;
  esac
done

PATH_PREFIX="/${PROJECT}/backend/"
mkdir -p "$(dirname "$OUT_FILE")"

# Build base AWS command (profile optional)
AWS_BASE=(aws ssm get-parameters-by-path --path "$PATH_PREFIX" --recursive --region "$REGION" --max-results 10 --output json)
[[ -n "$WITH_DECRYPT" ]] && AWS_BASE+=("$WITH_DECRYPT")
if [[ "$PROFILE" != "-" ]]; then
  AWS_BASE=(aws --profile "$PROFILE" ssm get-parameters-by-path --path "$PATH_PREFIX" --recursive --region "$REGION" --max-results 10 --output json)
  [[ -n "$WITH_DECRYPT" ]] && AWS_BASE+=(--with-decryption)
fi

echo "🔎 Exporting SSM params → .env"
echo "  • project:      $PROJECT"
echo "  • environment:  $ENVIRONMENT"
echo "  • region:       $REGION"
echo "  • profile:      ${PROFILE:-<default>}"
echo "  • prefix:       $PATH_PREFIX"
[[ -n "$SERVICE_FILTER" ]] && echo "  • service only:  $SERVICE_FILTER"
echo "  • decrypt:      $( [[ -n "$WITH_DECRYPT" ]] && echo yes || echo no )"
echo "  • out file:     $OUT_FILE"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# === Fetch all pages ===
NEXT_TOKEN=""
PAGES_JSON="$TMP_DIR/pages.jsonl"; : > "$PAGES_JSON"
while : ; do
  CMD=("${AWS_BASE[@]}")
  [[ -n "$NEXT_TOKEN" ]] && CMD+=(--next-token "$NEXT_TOKEN")

  ERR_FILE="$(mktemp)"
  set +e
  RESP_JSON="$("${CMD[@]}" 2>"$ERR_FILE")"
  STATUS=$?
  set -e
  if [[ $STATUS -ne 0 ]]; then
    echo "❌ Failed to fetch parameters from SSM:"
    cat "$ERR_FILE"
    rm -f "$ERR_FILE"
    exit $STATUS
  fi
  rm -f "$ERR_FILE"

  # Write page's Parameters array to a JSONL file (one array per line)
  echo "$RESP_JSON" | jq '.Parameters' >> "$PAGES_JSON"

  NEXT_TOKEN="$(echo "$RESP_JSON" | jq -r '.NextToken // empty')"
  [[ -z "$NEXT_TOKEN" ]] && break
done

# === Flatten to a single JSON array of objects we care about ===
# Each element: { service, env, key, value }
ROWS_JSON="$TMP_DIR/rows.json"
jq -s --arg proj "$PROJECT" --arg env "$ENVIRONMENT" '
  add                      # merge arrays from pages into one
  | map({Name,Value})
  | map(
      . as $p
      | ($p.Name | ltrimstr("/")) as $trim
      | select($trim | startswith($proj + "/backend/"))
      | ($trim | sub("^" + $proj + "/backend/"; "")) as $rest
      | ($rest | split("/")) as $parts
      | select(($parts | length) >= 3)
      | {service: ($parts[0] | ascii_downcase), env: $parts[1], key: $parts[2], value: $p.Value}
    )
  | map(select(.env == $env))
' "$PAGES_JSON" > "$ROWS_JSON"

# Optional service filter
if [[ -n "$SERVICE_FILTER" ]]; then
  jq --arg svc "$SERVICE_FILTER" '[ .[] | select(.service == $svc) ]' "$ROWS_JSON" > "$ROWS_JSON.f" && mv "$ROWS_JSON.f" "$ROWS_JSON"
fi

COUNT=$(jq 'length' "$ROWS_JSON")
if [[ "$COUNT" -eq 0 ]]; then
  echo "ℹ️  No parameters found for $PROJECT backend ($ENVIRONMENT) at $PATH_PREFIX"
  {
    echo "# generated from SSM on $(date -Is)"
    echo "# project=$PROJECT env=$ENVIRONMENT region=$REGION"
  } > "$OUT_FILE"
  chmod 600 "$OUT_FILE"
  exit 0
fi

# Warn on duplicate keys across different services
DUP_KEYS_FILE="$TMP_DIR/dup_keys.txt"
jq -r '.[].key' "$ROWS_JSON" | sort | uniq -d > "$DUP_KEYS_FILE" || true
DUP_WARNED=0
[[ -s "$DUP_KEYS_FILE" ]] && DUP_WARNED=1

# Stable sort by service, then key
SORTED_JSON="$TMP_DIR/sorted.json"
jq 'sort_by(.service, .key)' "$ROWS_JSON" > "$SORTED_JSON"

# Quoter: turn arbitrary content into a single-line .env-safe value.
# - Replace CRLF/CR with LF; then replace LF with literal "\n"
# - Escape single quotes inside
# - If value is strictly [A-Za-z0-9_./:@+-], keep unquoted; else single-quote it
quote_value() {
  local v="$1"
  # Normalize newlines and collapse to \n
  v="${v//$'\r'/}"                 # remove CR
  v="${v//$'\n'/\\n}"              # turn LF into literal \n
  if [[ "$v" =~ ^[A-Za-z0-9_./:@+-]+$ ]]; then
    printf "%s" "$v"
  else
    # escape single quotes: ' -> '\''  (close, escape, reopen)
    printf "%s" "$v" | sed "s/'/'\\\\''/g" | awk '{print "\x27"$0"\x27"}'
  fi
}

# Emit .env
{
  echo "# generated from SSM on $(date -Is)"
  echo "# project=$PROJECT env=$ENVIRONMENT region=$REGION"
  [[ -n "$SERVICE_FILTER" ]] && echo "# service-filter=$SERVICE_FILTER"
  [[ $DUP_WARNED -eq 1 ]] && echo "# WARNING: Duplicate keys exist across services; last write wins."

  LAST_SVC=""
  # Iterate over compact JSON objects; extract fields per iteration to preserve raw content
  while IFS= read -r obj; do
    svc="$(jq -r '.service' <<<"$obj")"
    key="$(jq -r '.key' <<<"$obj")"
    # Use jq -r to get the *real* string (with newlines), then pass to quote_value
    val="$(jq -r '.value' <<<"$obj")"

    if [[ "$svc" != "$LAST_SVC" ]]; then
      echo ""
      echo "# service=${svc}"
      LAST_SVC="$svc"
    fi
    printf "%s=%s\n" "$key" "$(quote_value "$val")"
  done < <(jq -c '.[]' "$SORTED_JSON")
} > "$OUT_FILE"

chmod 600 "$OUT_FILE"
echo "✅ Wrote $OUT_FILE (${COUNT} entries)"
