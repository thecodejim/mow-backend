#!/usr/bin/env bash
# get-owned-amis.sh
# Lists private AMIs you own across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-owned-amis.sh [options]
#
# Options:
#   -p, --profile PROFILE     AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE           console | jsonl | csv | all   (default: console)
#       --jsonl FILE          JSONL output (default: owned-amis.jsonl)
#       --csv FILE            CSV output  (default: owned-amis.csv)
#       --regions "r1 r2"     Space-separated region override (default: discover via EC2)
#       --name-contains STR   Filter AMIs whose .Name contains STR (case-insensitive)
#       --archs "a,b"         Filter by Architecture list (e.g., x86_64,arm64)
#   -h, --help                Show help
#
# Examples:
#   ./get-owned-amis.sh --profile admin-cli-sso
#   ./get-owned-amis.sh -p admin-cli-sso -m jsonl
#   ./get-owned-amis.sh -p admin-cli-sso -m csv
#   ./get-owned-amis.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --name-contains base --archs x86_64

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
JSONL_FILE="owned-amis.jsonl"
CSV_FILE="owned-amis.csv"
REGIONS_OVERRIDE=""
NAME_CONTAINS=""
ARCHS_FILTER=""

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-owned-amis.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --name-contains my-base-image
  --archs x86_64,arm64
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl (only objects), $2 = output csv
  # Slurp safely; union headers; arrays/objects => compact JSON; null => empty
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
    --name-contains) NAME_CONTAINS="${2-}"; shift 2 ;;
    --archs) ARCHS_FILTER="${2-}"; shift 2 ;;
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
TMP_RAW="$(mktemp -t owned-amis.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILTERED"' EXIT

echo "Scanning owned AMIs across regions..."
for r in $REGIONS; do
  echo "-> Checking AMIs in $r ..."
  aws ec2 describe-images \
    --owners self \
    --region "$r" \
    --profile "$PROFILE" \
    --output json \
  | jq -c --arg region "$r" '.Images[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Sanitize ---------------------------
TMP_CLEAN="$(mktemp -t owned-amis.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

# --------------------------- Optional filtering -----------------
TMP_FILTERED="$TMP_CLEAN"

# Name contains filter (case-insensitive substring on .Name)
if [[ -n "$NAME_CONTAINS" ]]; then
  # Escape for jq regex; use test with "i" for case-insensitive
  jq --arg q "$NAME_CONTAINS" -c '
    select( (.Name // "") | test($q; "i") )
  ' "$TMP_FILTERED" > "${TMP_FILTERED}.name" || true
  TMP_FILTERED="${TMP_FILTERED}.name"
fi

# Architecture filter: comma-separated list (e.g., x86_64,arm64)
if [[ -n "$ARCHS_FILTER" ]]; then
  IFS=',' read -r -a _archs <<< "$ARCHS_FILTER"
  jq --argjson archs "$(printf '%s\n' "${_archs[@]}" | awk '{print tolower($0)}' | jq -R . | jq -s .)" -c '
    select( (.Architecture // "" | ascii_downcase) as $a | ($a | IN($archs[])) )
  ' "$TMP_FILTERED" > "${TMP_FILTERED}.arch" || true
  TMP_FILTERED="${TMP_FILTERED}.arch"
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
  echo " Owned AMIs (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"

  echo "Per-region counts:"
  if [[ -s "$TMP_FILTERED" ]]; then
    jq -r '.Region' < "$TMP_FILTERED" | sort | uniq -c | awk '{printf "  - %s: %s\n", $2, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "AMIs:"
  print_objects_console "$TMP_FILTERED" "Image"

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
