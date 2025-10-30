#!/usr/bin/env bash
# get-all-tagged-resources.sh
# Collects all taggable AWS resources across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-all-tagged-resources.sh [options]
#
# Options:
#   -p, --profile PROFILE    AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE          console | jsonl | csv | all   (default: console)
#       --jsonl FILE         JSONL output file (default: all-tagged-resources.jsonl)
#       --csv FILE           CSV output file   (default: all-tagged-resources.csv)
#       --regions "r1 r2"    Space-separated region override (default: discover via EC2)
#       --include-compliance Include compliance details in results
#   -h, --help               Show help
#
# Examples:
#   ./get-all-tagged-resources.sh --profile admin-cli-sso
#   ./get-all-tagged-resources.sh -p admin-cli-sso -m jsonl
#   ./get-all-tagged-resources.sh -p admin-cli-sso -m csv
#   ./get-all-tagged-resources.sh -p admin-cli-sso -m all --include-compliance

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
JSONL_FILE="all-tagged-resources.jsonl"
CSV_FILE="all-tagged-resources.csv"
REGIONS_OVERRIDE=""
INCLUDE_COMPLIANCE=0

# --------------------------- Helpers ----------------------------
usage() { sed -n '1,80p' "$0" | sed -n '1,60p' | sed -n '1,60p' >/dev/null; cat "$0" | awk 'NR==1,/# Examples:/{print}'; exit 0; }
die() { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }

# --------------------------- Arg parse --------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2 ;;
    --jsonl) JSONL_FILE="${2-}"; shift 2 ;;
    --csv) CSV_FILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --include-compliance) INCLUDE_COMPLIANCE=1; shift ;;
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

if [[ -z "${REGIONS// }" ]]; then
  die "No regions found."
fi

# --------------------------- Collect to temp JSONL --------------
TMP_JSONL="$(mktemp -t tagged-resources.XXXXXX.jsonl)"
trap 'rm -f "$TMP_JSONL"' EXIT

echo "Scanning resources across regions..."
for r in $REGIONS; do
  echo "-> Scanning $r ..."
  if [[ $INCLUDE_COMPLIANCE -eq 1 ]]; then
    aws resourcegroupstaggingapi get-resources \
      --include-compliance-details \
      --region "$r" \
      --output json \
      --profile "$PROFILE" \
    | jq -c --arg region "$r" '.ResourceTagMappingList[]? | . + {Region:$region}' \
    >> "$TMP_JSONL" || true
  else
    aws resourcegroupstaggingapi get-resources \
      --region "$r" \
      --output json \
      --profile "$PROFILE" \
    | jq -c --arg region "$r" '.ResourceTagMappingList[]? | . + {Region:$region}' \
    >> "$TMP_JSONL" || true
  fi
done

TOTAL_COUNT=$(wc -l < "$TMP_JSONL" | tr -d '[:space:]')
echo "Total resources found: ${TOTAL_COUNT:-0}"

# --------------------------- Output: JSONL ----------------------
emit_jsonl() {
  : > "$JSONL_FILE"
  cat "$TMP_JSONL" >> "$JSONL_FILE"
  echo "✅ Wrote JSONL: $JSONL_FILE"
}

# --------------------------- Output: CSV (all fields) -----------
# Union of keys across all rows; arrays/objects => compact JSON; null => empty.
emit_csv() {
  jq -r '
    [inputs] as $rows
    | ($rows | map(keys_unsorted) | add | unique) as $cols
    | ($cols | join(",")),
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
  ' < "$TMP_JSONL" > "$CSV_FILE"
  echo "✅ Wrote CSV: $CSV_FILE"
}

# --------------------------- Output: Console (all fields) -------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " AWS Tagged Resources (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${TOTAL_COUNT:-0}"
  echo "------------------------------------------------------------"

  # Per-region counts
  echo "Per-region counts:"
  awk '{print}' "$TMP_JSONL" \
  | jq -r '.Region' \
  | sort | uniq -c \
  | awk '{printf "  - %s: %s\n", $2, $1}'

  echo
  echo "Resources:"
  # Print each object with sorted keys; arrays/objects as compact JSON
  awk '{print}' "$TMP_JSONL" \
  | jq -cr 'to_entries | sort_by(.key) | .[] | "  - " + .key + ": " + ( .value | if type=="array" or type=="object" then (tojson) else tostring end )' \
  | awk '
      BEGIN { prev=""; }
      {
        split($0, a, ": ");
        key=a[1];
        if (key=="  - Region") { print ""; print "  - Resource:"; }
        print $0;
      }
    '
  echo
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
