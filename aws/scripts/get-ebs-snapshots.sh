#!/usr/bin/env bash
# get-ebs-snapshots.sh
# Lists all EBS snapshots you own across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-ebs-snapshots.sh [options]
#
# Options:
#   -p, --profile PROFILE    AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE          console | jsonl | csv | all   (default: console)
#       --jsonl FILE         JSONL output (default: ebs-snapshots.jsonl)
#       --csv FILE           CSV output  (default: ebs-snapshots.csv)
#       --regions "r1 r2"    Space-separated region override (default: discover via EC2)
#       --states "s1,s2"     Filter by snapshot state (e.g., completed,pending)
#   -h, --help               Show help
#
# Examples:
#   ./get-ebs-snapshots.sh --profile admin-cli-sso
#   ./get-ebs-snapshots.sh -p admin-cli-sso -m jsonl
#   ./get-ebs-snapshots.sh -p admin-cli-sso -m csv
#   ./get-ebs-snapshots.sh -p admin-cli-sso -m all --states completed

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="ebs-snapshots.jsonl"
CSV_FILE="ebs-snapshots.csv"
REGIONS_OVERRIDE=""
STATES_FILTER=""

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-ebs-snapshots.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --states completed,pending
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl, $2 = output csv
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
    --csv) CSV_FILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --states) STATES_FILTER="${2-}"; shift 2 ;;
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
TMP_RAW="$(mktemp -t ebs-snaps.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILTERED"' EXIT

echo "Scanning EBS snapshots across regions..."
for r in $REGIONS; do
  echo "-> $r snapshots"
  aws ec2 describe-snapshots \
    --owner-ids self \
    --region "$r" \
    --profile "$PROFILE" \
    --output json \
  | jq -c --arg region "$r" '.Snapshots[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Sanitize ---------------------------
TMP_CLEAN="$(mktemp -t ebs-snaps.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

# --------------------------- Optional filtering -----------------
TMP_FILTERED="$TMP_CLEAN"
if [[ -n "$STATES_FILTER" ]]; then
  IFS=',' read -r -a _states <<< "$STATES_FILTER"
  jq --argjson states "$(printf '%s\n' "${_states[@]}" | awk '{print tolower($0)}' | jq -R . | jq -s .)" -c '
    select(.State? as $s | ($s|ascii_downcase) as $sl | ($sl | IN($states[])))
  ' "$TMP_CLEAN" > "${TMP_CLEAN}.filtered" || true
  TMP_FILTERED="${TMP_CLEAN}.filtered"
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
  echo " EBS Snapshots (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"

  echo "Per-region counts (by state):"
  if [[ -s "$TMP_FILTERED" ]]; then
    jq -r '[.Region, (.State // "unknown")] | @tsv' < "$TMP_FILTERED" \
    | awk -F'\t' '{print $1"\t"$2}' \
    | sort | uniq -c \
    | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "Snapshots:"
  print_objects_console "$TMP_FILTERED" "Snapshot"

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
