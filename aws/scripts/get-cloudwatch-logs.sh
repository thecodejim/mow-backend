#!/usr/bin/env bash
# get-cloudwatch-logs.sh
# Lists CloudWatch Log Groups across regions (all fields preserved).
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-cloudwatch-logs.sh [options]
#
# Options:
#   -p, --profile PROFILE       AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE             console | jsonl | csv | all   (default: console)
#       --jsonl FILE            JSONL output (default: cloudwatch-log-groups.jsonl)
#       --csv FILE              CSV output  (default: cloudwatch-log-groups.csv)
#       --regions "r1 r2"       Space-separated region override (default: discover via EC2)
#       --name-contains STR     Filter by log group name substring (case-insensitive)
#       --min-retention DAYS    Keep only groups with retentionInDays >= DAYS (numeric)
#       --class STANDARD|INFREQUENT
#   -h, --help                  Show help
#
# Examples:
#   ./get-cloudwatch-logs.sh --profile admin-cli-sso
#   ./get-cloudwatch-logs.sh -p admin-cli-sso -m csv --min-retention 30
#   ./get-cloudwatch-logs.sh -p admin-cli-sso -m all --name-contains "/aws/lambda/"

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="cloudwatch-log-groups.jsonl"
CSV_FILE="cloudwatch-log-groups.csv"
REGIONS_OVERRIDE=""
NAME_CONTAINS=""
MIN_RETENTION=""
CLASS_FILTER=""

# --------------------------- Helpers ----------------------------
die(){ echo "Error: $*" >&2; exit 1; }
need_cmd(){ command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage(){ cat <<'USAGE'
Usage:
  get-cloudwatch-logs.sh [options]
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
    --csv)  CSV_FILE="${2-}"; shift 2;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2;;
    --name-contains) NAME_CONTAINS="${2-}"; shift 2;;
    --min-retention) MIN_RETENTION="${2-}"; shift 2;;
    --class) CLASS_FILTER="${2-}"; shift 2;;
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
TMP_RAW="$(mktemp -t cw-logs.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILT"' EXIT

echo "Scanning CloudWatch Log Groups across regions..."
for r in $REGIONS; do
  echo "-> $r log groups"
  aws logs describe-log-groups --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.logGroups[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Sanitize + filters -----------------
TMP_CLEAN="$(mktemp -t cw-logs.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true
TMP_FILT="$TMP_CLEAN"

if [[ -n "$NAME_CONTAINS" ]]; then
  jq --arg q "$NAME_CONTAINS" -c 'select( (.logGroupName // "") | test($q; "i") )' "$TMP_FILT" > "${TMP_FILT}.name" || true
  TMP_FILT="${TMP_FILT}.name"
fi

if [[ -n "$MIN_RETENTION" ]]; then
  jq --argjson min "$MIN_RETENTION" -c 'select( ( .retentionInDays // 0 ) >= $min )' "$TMP_FILT" > "${TMP_FILT}.ret" || true
  TMP_FILT="${TMP_FILT}.ret"
fi

if [[ -n "$CLASS_FILTER" ]]; then
  lc_class="$(printf '%s' "$CLASS_FILTER" | awk '{print toupper($0)}')"
  jq --arg cls "$lc_class" -c 'select( ( .logGroupClass // "" ) == $cls )' "$TMP_FILT" > "${TMP_FILT}.cls" || true
  TMP_FILT="${TMP_FILT}.cls"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILT" | wc -l | tr -d '[:space:]')

# --------------------------- Outputs ----------------------------
emit_jsonl(){ : > "$JSONL_FILE"; cat "$TMP_FILT" >> "$JSONL_FILE"; echo "✅ Wrote JSONL: $JSONL_FILE"; }
emit_csv(){ jsonl_to_csv "$TMP_FILT" "$CSV_FILE"; echo "✅ Wrote CSV: $CSV_FILE"; }

pretty_console(){
  echo
  echo "------------------------------------------------------------"
  echo " CloudWatch Log Groups (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"
  echo "Per-region counts:"
  if [[ -s "$TMP_FILT" ]]; then
    jq -r '.Region' < "$TMP_FILT" | sort | uniq -c | awk '{printf "  - %s: %s\n", $2, $1}'
  else echo "  (none)"; fi
  echo
  echo "Log Groups:"
  print_objects_console "$TMP_FILT" "LogGroup"
  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
