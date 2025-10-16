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

set -euo pipefail

if [[ $# -lt 5 ]]; then
  echo "Usage: $0 <aws-profile|-> <region> <project> <environment> <out-file> [--service <name>] [--no-decrypt]"
  exit 1
fi

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ $1 is required but not installed."; exit 1; }; }
need aws
need jq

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
      echo "❌ Unknown option: $1"
      exit 1;;
    *)
      echo "❌ Unexpected positional argument: $1"
      exit 1;;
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
RAW_JSON="$TMP_DIR/resp.json"
> "$RAW_JSON"

# Paginate get-parameters-by-path (uses NextToken)
NEXT_TOKEN=""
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

  # Append page
  echo "$RESP_JSON" | jq '.Parameters' >> "$RAW_JSON"

  NEXT_TOKEN="$(echo "$RESP_JSON" | jq -r '.NextToken // empty')"
  [[ -z "$NEXT_TOKEN" ]] && break
done

# Merge pages into one array
# RAW_JSON contains multiple arrays, one per page, so jq -s flattens: [page1, page2, ...] | add
ALL_PARAMS_JSON="$(jq -s 'add | map({Name,Value})' "$RAW_JSON")"

# Filter by environment and (optional) service; map to rows: service \t key \t value
SERVICE_RE='^[^/]+/backend/([^/]+)/([^/]+)/([^/]+)$' # matches project/backend/<service>/<env>/<key> (without leading slash)
ROWS="$TMP_DIR/rows.tsv"; : > "$ROWS"
echo "$ALL_PARAMS_JSON" | jq -r --arg proj "$PROJECT" --arg env "$ENVIRONMENT" '
  .[]
  | .Name as $n
  | ($n | ltrimstr("/")) as $trim
  | select($trim | startswith($proj + "/backend/"))
  | ($trim | gsub("^" + $proj + "/backend/"; "")) as $rest
  | ($rest | split("/")) as $parts
  | select(($parts | length) >= 3)
  | {service: $parts[0], env: $parts[1], key: $parts[2], value: .Value}
  | select(.env == $env)
  | "\(.service)\t\(.key)\t\(.value)"
' > "$ROWS"

# Optional service filter
if [[ -n "$SERVICE_FILTER" ]]; then
  awk -v svc="$SERVICE_FILTER" -F'\t' '$1==svc {print $0}' "$ROWS" > "$ROWS.filtered" || true
  mv "$ROWS.filtered" "$ROWS"
fi

COUNT=$(wc -l < "$ROWS" | tr -d '[:space:]')
if [[ "$COUNT" -eq 0 ]]; then
  echo "ℹ️  No parameters found for $PROJECT backend ($ENVIRONMENT) at $PATH_PREFIX"
  # Still write an empty .env header to avoid downstream surprises
  {
    echo "# generated from SSM on $(date -Is)"
    echo "# project=$PROJECT env=$ENVIRONMENT region=$REGION"
  } > "$OUT_FILE"
  chmod 600 "$OUT_FILE"
  exit 0
fi

# Write .env, grouped by service, warn on duplicate keys across services
# Define a quoting function: single-quote if value has spaces or special chars; escape single quotes.
quote_val() {
  local v="$1"
  if [[ "$v" =~ ^[A-Za-z0-9_./:@+-]+$ ]]; then
    printf "%s" "$v"
  else
    # escape single quotes: ' -> '\''  (close, escape, reopen)
    printf "%s" "$v" | sed "s/'/'\\\\''/g" | awk '{print "\x27"$0"\x27"}'
  fi
}

# Build an ordered list: service, key, value — sorted by service then key for stability
sort -k1,1 -k2,2 "$ROWS" > "$ROWS.sorted"

# Detect duplicate keys across different services
DUP_WARNED=0
DUP_FILE="$TMP_DIR/keys.txt"; cut -f2 "$ROWS.sorted" | sort | uniq -d > "$DUP_FILE" || true
if [[ -s "$DUP_FILE" ]]; then
  echo "⚠️  Duplicate KEY names detected across services (last one wins):"
  nl -w2 -s'. ' "$DUP_FILE" >&2
  DUP_WARNED=1
fi

# Emit .env
{
  echo "# generated from SSM on $(date -Is)"
  echo "# project=$PROJECT env=$ENVIRONMENT region=$REGION"
  [[ -n "$SERVICE_FILTER" ]] && echo "# service-filter=$SERVICE_FILTER"
  [[ $DUP_WARNED -eq 1 ]] && echo "# WARNING: Duplicate keys exist across services; last write wins."

  LAST_SVC=""
  while IFS=$'\t' read -r svc key val; do
    # normalize service to lowercase for header (keys remain original case)
    svc_lc="$(echo "$svc" | tr '[:upper:]' '[:lower:]')"
    if [[ "$svc_lc" != "$LAST_SVC" ]]; then
      echo ""
      echo "# service=${svc_lc}"
      LAST_SVC="$svc_lc"
    fi
    printf "%s=%s\n" "$key" "$(quote_val "$val")"
  done < "$ROWS.sorted"
} > "$OUT_FILE"

chmod 600 "$OUT_FILE"
echo "✅ Wrote $OUT_FILE (${COUNT} entries)"
