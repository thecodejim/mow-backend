#!/usr/bin/env bash
# get-cloudformation-stacks.sh
# Lists CloudFormation stacks across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-cloudformation-stacks.sh [options]
#
# Options:
#   -p, --profile PROFILE       AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE             console | jsonl | csv | all   (default: console)
#       --jsonl FILE            JSONL output (default: cloudformation-stacks.jsonl)
#       --csv FILE              CSV output  (default: cloudformation-stacks.csv)
#       --regions "r1 r2"       Space-separated region override (default: discover via EC2)
#       --status "s1,s2"        Filter by StackStatus (e.g., CREATE_COMPLETE,UPDATE_COMPLETE)
#       --include-resources     Include per-stack Resources via list-stack-resources
#   -h, --help                  Show help
#
# Examples:
#   ./get-cloudformation-stacks.sh --profile admin-cli-sso
#   ./get-cloudformation-stacks.sh -p admin-cli-sso -m jsonl
#   ./get-cloudformation-stacks.sh -p admin-cli-sso -m csv
#   ./get-cloudformation-stacks.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --status CREATE_COMPLETE

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # env or --profile
JSONL_FILE="cloudformation-stacks.jsonl"
CSV_FILE="cloudformation-stacks.csv"
REGIONS_OVERRIDE=""
STATUS_FILTER=""
INC_RESOURCES=0

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-cloudformation-stacks.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --status CREATE_COMPLETE,UPDATE_COMPLETE
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl (only objects), $2 = output csv
  jq -rs '
    . as $rows
    | ( if ($rows|length) == 0 then [] else ([$rows[]|keys_unsorted] | add | unique) end ) as $cols
    | if ($cols|length)==0
      then empty
      else
        ($cols | @csv),
        ( $rows[]?
          | [ . as $o
              | $cols[]
              | ( $o[.] |
                  if . == null then ""
                  elif (type=="array" or type=="object") then (tojson)
                  else tostring end
                )
            ] | @csv
          )
      end
  ' < "$1" > "$2"
}

print_objects_console() {
  # $1 = input jsonl (only objects), $2 = label
  local infile="$1" label="$2"
  if [[ -s "$infile" ]]; then
    jq -c 'select(type=="object")' "$infile" \
    | while IFS= read -r line; do
        echo "  - $label:"
        printf "%s\n" "$line" \
        | jq -r '
            to_entries
            | sort_by(.key)
            | .[]
            | "    \(.key): " + ( .value | if type=="array" or type=="object" then (tojson) else tostring end )
          '
        echo
      done
  else
    echo "  (none)"
  fi
}

# --------------------------- Arg parse --------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2 ;;
    --jsonl) JSONL_FILE="${2-}"; shift 2 ;;
    --csv)  CSV_FILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --status) STATUS_FILTER="${2-}"; shift 2 ;;
    --include-resources) INC_RESOURCES=1; shift ;;
    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws
need_cmd jq

# --------------------------- Discover regions -------------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  echo "Fetching list of AWS regions (profile: $PROFILE)..."
  REGIONS=$(aws ec2 describe-regions \
    --query "Regions[].RegionName" \
    --output text \
    --profile "$PROFILE")
fi
[[ -n "${REGIONS// }" ]] || die "No regions found."

# --------------------------- Collect ----------------------------
TMP_RAW="$(mktemp -t cfn-stacks.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILTERED"' EXIT

echo "Scanning CloudFormation stacks across regions..."
for r in $REGIONS; do
  echo "-> $r CloudFormation stacks"
  aws cloudformation describe-stacks --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.Stacks[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Optional enrichment ----------------
if [[ $INC_RESOURCES -eq 1 && -s "$TMP_RAW" ]]; then
  echo "Enriching with stack resources..."
  while IFS= read -r line; do
    name="$(jq -r '.StackName // empty' <<< "$line")"
    region="$(jq -r '.Region // empty' <<< "$line")"
    if [[ -n "$name" && -n "$region" ]]; then
      res_json="$(aws cloudformation list-stack-resources --stack-name "$name" --region "$region" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" \
      | jq -c --argjson r "$res_json" '. + {Resources: ($r.StackResourceSummaries // [])}'
    else
      printf '%s\n' "$line"
    fi
  done < <(jq -c 'select(type=="object")' "$TMP_RAW") > "${TMP_RAW}.res" || true
  mv "${TMP_RAW}.res" "$TMP_RAW"
fi

# --------------------------- Sanitize ---------------------------
TMP_CLEAN="$(mktemp -t cfn-stacks.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

# --------------------------- Optional filtering -----------------
TMP_FILTERED="$TMP_CLEAN"
if [[ -n "$STATUS_FILTER" ]]; then
  IFS=',' read -r -a _statuses <<< "$STATUS_FILTER"
  jq --argjson sts "$(printf '%s\n' "${_statuses[@]}" | jq -R . | jq -s .)" -c '
    select( (.StackStatus // "") as $s | ($s | IN($sts[])) )
  ' "$TMP_CLEAN" > "${TMP_CLEAN}.status" || true
  TMP_FILTERED="${TMP_CLEAN}.status"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILTERED" | wc -l | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$JSONL_FILE"
  cat "$TMP_FILTERED" >> "$JSONL_FILE"
  echo "✅ Wrote JSONL: $JSONL_FILE"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  jsonl_to_csv "$TMP_FILTERED" "$CSV_FILE"
  echo "✅ Wrote CSV: $CSV_FILE"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " CloudFormation Stacks (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"

  echo "Per-region counts (by status):"
  if [[ -s "$TMP_FILTERED" ]]; then
    jq -r '[.Region, (.StackStatus // "unknown")] | @tsv' < "$TMP_FILTERED" \
    | awk -F'\t' '{print $1"\t"$2}' \
    | sort | uniq -c \
    | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "Stacks:"
  print_objects_console "$TMP_FILTERED" "Stack"

  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

# --------------------------- Dispatch --------------------------
case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
