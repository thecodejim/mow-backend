#!/usr/bin/env bash
# get-lambda-inventory.sh
# Lists Lambda functions across regions (optionally with concurrency/URL/alises/versions).
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-lambda-inventory.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --jsonl FILE             JSONL output (default: lambda-functions.jsonl)
#       --csv FILE               CSV output  (default: lambda-functions.csv)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#       --name-contains STR      Filter by function name substring (case-insensitive)
#       --include-concurrency    Add get-function-concurrency (ReservedConcurrentExecutions)
#       --include-url            Add get-function-url-config (if present)
#       --include-aliases        Add list-aliases[]
#       --include-versions       Add list-versions-by-function[]
#       --include-all            Include all enrichers above
#   -h, --help                   Show help
#
# Examples:
#   ./get-lambda-inventory.sh --profile admin-cli-sso
#   ./get-lambda-inventory.sh -p admin-cli-sso -m csv --include-concurrency
#   ./get-lambda-inventory.sh -p admin-cli-sso -m all --include-all

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="lambda-functions.jsonl"
CSV_FILE="lambda-functions.csv"
REGIONS_OVERRIDE=""
NAME_CONTAINS=""
INC_CONC=0; INC_URL=0; INC_ALIASES=0; INC_VERS=0

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage(){ sed -n '1,60p' "$0" >/dev/null 2>&1 || true; cat <<'USAGE'
Usage:
  get-lambda-inventory.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --name-contains api
  --include-all
USAGE
exit 0; }

jsonl_to_csv(){ jq -rs '
  . as $rows
  | (if ($rows|length)==0 then [] else ([$rows[]|keys_unsorted]|add|unique) end) as $cols
  | if ($cols|length)==0 then empty
    else
      ($cols|@csv),
      ( $rows[]? | [ . as $o | $cols[] | ( $o[.] |
          if .==null then "" elif (type=="array" or type=="object") then (tojson) else tostring end
        ) ] | @csv )
    end
' < "$1" > "$2"; }

print_objects_console(){
  local infile="$1" label="$2"
  if [[ -s "$infile" ]]; then
    jq -c 'select(type=="object")' "$infile" \
    | while IFS= read -r line; do
        echo "  - $label:"
        printf "%s\n" "$line" | jq -r '
          to_entries | sort_by(.key) | .[]
          | "    \(.key): " + ( .value | if type=="array" or type=="object" then (tojson) else tostring end )'
        echo
      done
  else
    echo "  (none)"
  fi
}

# --------------------------- Args -------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2;;
    --jsonl) JSONL_FILE="${2-}"; shift 2;;
    --csv) CSV_FILE="${2-}"; shift 2;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2;;
    --name-contains) NAME_CONTAINS="${2-}"; shift 2;;
    --include-concurrency) INC_CONC=1; shift;;
    --include-url)         INC_URL=1;  shift;;
    --include-aliases)     INC_ALIASES=1; shift;;
    --include-versions)    INC_VERS=1; shift;;
    --include-all)         INC_CONC=1; INC_URL=1; INC_ALIASES=1; INC_VERS=1; shift;;
    -h|--help) usage;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws; need_cmd jq

# --------------------------- Regions ----------------------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then REGIONS="$REGIONS_OVERRIDE"
else
  echo "Fetching list of AWS regions (profile: $PROFILE)..."
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi
[[ -n "${REGIONS// }" ]] || die "No regions found."

# --------------------------- Collect ----------------------------
TMP_RAW="$(mktemp -t lambda.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILT"' EXIT

echo "Scanning Lambda functions across regions..."
for r in $REGIONS; do
  echo "-> $r Lambda functions"
  aws lambda list-functions --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.Functions[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Enrich (optional) ------------------
if [[ -s "$TMP_RAW" ]]; then
  # Concurrency
  if [[ $INC_CONC -eq 1 ]]; then
    echo "Enriching with function concurrency..."
    while IFS= read -r line; do
      fn="$(jq -r '.FunctionName' <<< "$line")"
      r="$(jq -r '.Region' <<< "$line")"
      conc="$(aws lambda get-function-concurrency --function-name "$fn" --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" | jq -c --argjson c "$conc" '. + {Concurrency: ($c | if .ReservedConcurrentExecutions? then . else null end)}'
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.c" && mv "${TMP_RAW}.c" "$TMP_RAW"
  fi
  # URL config
  if [[ $INC_URL -eq 1 ]]; then
    echo "Enriching with function URL config..."
    while IFS= read -r line; do
      fn="$(jq -r '.FunctionName' <<< "$line")"
      r="$(jq -r '.Region' <<< "$line")"
      url="$(aws lambda get-function-url-config --function-name "$fn" --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" | jq -c --argjson u "$url" '. + {FunctionUrl: ($u.FunctionUrl // null), AuthType: ($u.AuthType // null)}'
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.u" && mv "${TMP_RAW}.u" "$TMP_RAW"
  fi
  # Aliases
  if [[ $INC_ALIASES -eq 1 ]]; then
    echo "Enriching with aliases..."
    while IFS= read -r line; do
      fn="$(jq -r '.FunctionName' <<< "$line")"
      r="$(jq -r '.Region' <<< "$line")"
      al="$(aws lambda list-aliases --function-name "$fn" --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" | jq -c --argjson a "$al" '. + {Aliases: ($a.Aliases // [])}'
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.a" && mv "${TMP_RAW}.a" "$TMP_RAW"
  fi
  # Versions
  if [[ $INC_VERS -eq 1 ]]; then
    echo "Enriching with versions..."
    while IFS= read -r line; do
      fn="$(jq -r '.FunctionName' <<< "$line")"
      r="$(jq -r '.Region' <<< "$line")"
      vs="$(aws lambda list-versions-by-function --function-name "$fn" --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" | jq -c --argjson v "$vs" '. + {Versions: ($v.Versions // [])}'
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.v" && mv "${TMP_RAW}.v" "$TMP_RAW"
  fi
fi

# --------------------------- Sanitize + filter ------------------
TMP_CLEAN="$(mktemp -t lambda.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

TMP_FILT="$TMP_CLEAN"
if [[ -n "$NAME_CONTAINS" ]]; then
  jq --arg q "$NAME_CONTAINS" -c 'select( (.FunctionName // "") | test($q; "i"))' "$TMP_CLEAN" > "${TMP_CLEAN}.name" || true
  TMP_FILT="${TMP_CLEAN}.name"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILT" | wc -l | tr -d '[:space:]')

# --------------------------- Outputs ----------------------------
emit_jsonl(){ : > "$JSONL_FILE"; cat "$TMP_FILT" >> "$JSONL_FILE"; echo "✅ Wrote JSONL: $JSONL_FILE"; }
emit_csv(){ jsonl_to_csv "$TMP_FILT" "$CSV_FILE"; echo "✅ Wrote CSV: $CSV_FILE"; }

pretty_console(){
  echo
  echo "------------------------------------------------------------"
  echo " Lambda Functions (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"
  echo "Per-region counts (by runtime):"
  if [[ -s "$TMP_FILT" ]]; then
    jq -r '[.Region, (.Runtime // "unknown")] | @tsv' < "$TMP_FILT" \
    | sort | uniq -c | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else echo "  (none)"; fi
  echo
  echo "Functions:"
  print_objects_console "$TMP_FILT" "Function"
  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
