#!/usr/bin/env bash
# get-ec2-instances.sh
# Lists all EC2 instances across regions with full details.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-ec2-instances.sh [options]
#
# Options:
#   -p, --profile PROFILE    AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE          console | jsonl | csv | all   (default: console)
#       --jsonl FILE         JSONL output file (default: ec2-instances.jsonl)
#       --csv FILE           CSV output file   (default: ec2-instances.csv)
#       --regions "r1 r2"    Space-separated region override (default: discover via EC2)
#       --states "s1,s2"     Filter by instance states (e.g., running,stopped,terminated)
#   -h, --help               Show help
#
# Examples:
#   ./get-ec2-instances.sh --profile admin-cli-sso
#   ./get-ec2-instances.sh -p admin-cli-sso -m jsonl
#   ./get-ec2-instances.sh -p admin-cli-sso -m csv
#   ./get-ec2-instances.sh -p admin-cli-sso -m all --states running,stopped

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
JSONL_FILE="ec2-instances.jsonl"
CSV_FILE="ec2-instances.csv"
REGIONS_OVERRIDE=""
STATES_FILTER=""            # comma-separated list applied after collection

# --------------------------- Helpers ----------------------------
die() { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  sed -n '1,30p' "$0" >/dev/null 2>&1 || true
  cat <<'USAGE'
Usage:
  get-ec2-instances.sh [options]
Try with:
  --profile admin-cli-sso     (example profile, not a default)
  --mode console|jsonl|csv|all
  --states running,stopped
USAGE
  exit 0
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

# --------------------------- Collect instances ------------------
TMP_ALL="$(mktemp -t ec2-all.XXXXXX.jsonl)"
trap 'rm -f "$TMP_ALL" "$TMP_FILTERED"' EXIT

echo "Scanning EC2 instances across regions..."
for r in $REGIONS; do
  echo "-> Checking $r ..."
  # Gather complete instance objects, augment with Region and derived Name
  aws ec2 describe-instances \
    --region "$r" \
    --profile "$PROFILE" \
    --output json \
  | jq -c --arg region "$r" '
      .Reservations[]? .Instances[]? as $i
      | $i
      | . + {
          Region: $region,
          Name: (
            ((.Tags // []) | map(select(.Key=="Name") | .Value) | (.[0] // null))
          )
        }
    ' >> "$TMP_ALL" || true
done

TOTAL_ALL=$(wc -l < "$TMP_ALL" | tr -d '[:space:]')
echo "Total instances collected: ${TOTAL_ALL:-0}"

# --------------------------- Optional filtering -----------------
TMP_FILTERED="$TMP_ALL"
if [[ -n "$STATES_FILTER" ]]; then
  IFS=',' read -r -a _states <<< "$STATES_FILTER"
  # Normalize to lower for comparison
  jq --argjson states "$(printf '%s\n' "${_states[@]}" | awk '{print tolower($0)}' | jq -R . | jq -s .)" -c '
    select(.State? and (.State.Name? // "") as $s
           | ( [$s | ascii_downcase] | inside($states) )
          )
  ' "$TMP_ALL" > "${TMP_ALL}.filtered" || true
  TMP_FILTERED="${TMP_ALL}.filtered"
fi

TOTAL_COUNT=$(wc -l < "$TMP_FILTERED" | tr -d '[:space:]')
echo "Total instances after filters: ${TOTAL_COUNT:-0}"

# --------------------------- Output: JSONL ----------------------
emit_jsonl() {
  : > "$JSONL_FILE"
  cat "$TMP_FILTERED" >> "$JSONL_FILE"
  echo "✅ Wrote JSONL: $JSONL_FILE"
}

# --------------------------- Output: CSV (all fields) -----------
# Union of keys across rows; arrays/objects => compact JSON; null => empty.
emit_csv() {
  # Slurp the JSONL into an array (`-s`) so we always have a proper list to work with.
  # We compute the union of top-level keys for headers.
  # Arrays/objects are compact JSON; null becomes empty.
  jq -rs '
    . as $rows
    | ( if ($rows|length) == 0
        then []       # no rows => no headers
        else ( [$rows[] | keys_unsorted] | add | unique )
      end
      ) as $cols
    | if ($cols|length) == 0
      then empty      # write nothing for an empty dataset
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
  ' < "$TMP_FILTERED" > "$CSV_FILE"
  echo "✅ Wrote CSV: $CSV_FILE"
}

# --------------------------- Output: Console (all fields) -------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " EC2 Instances (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${TOTAL_COUNT:-0}"
  echo "------------------------------------------------------------"

  echo "Per-region counts (by state):"
  if [[ -s "$TMP_FILTERED" ]]; then
    jq -r '[.Region, (.State.Name // "unknown")] | @tsv' < "$TMP_FILTERED" \
    | awk -F'\t' '{print $1"\t"$2}' \
    | sort | uniq -c \
    | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "Instances:"
  if [[ -s "$TMP_FILTERED" ]]; then
    # Print each object with sorted keys; arrays/objects as compact JSON
    awk '{print}' "$TMP_FILTERED" \
    | while IFS= read -r line; do
        echo "  - Instance:"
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

  echo "Tip: use '-m jsonl' for raw JSONL or '-m csv' for spreadsheets."
}

# --------------------------- Dispatch --------------------------
case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
