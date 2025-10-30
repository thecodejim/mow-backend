#!/usr/bin/env bash
# get-unattached-ebs.sh
# Lists all unattached EBS volumes (State=available) across all regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-unattached-ebs.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --jsonl FILE             JSONL output (default: unattached-ebs-volumes.jsonl)
#       --csv FILE               CSV output  (default: unattached-ebs-volumes.csv)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#       --size-min GB            Filter: minimum size in GB
#       --size-max GB            Filter: maximum size in GB
#       --az STR                 Filter: match AvailabilityZone substring (case-insensitive)
#       --name-contains STR      Filter: tag:Name contains string
#   -h, --help                   Show help
#
# Examples:
#   ./get-unattached-ebs.sh --profile admin-cli-sso
#   ./get-unattached-ebs.sh -p admin-cli-sso -m csv
#   ./get-unattached-ebs.sh -p admin-cli-sso -m all --size-min 50 --name-contains backup

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="unattached-ebs-volumes.jsonl"
CSV_FILE="unattached-ebs-volumes.csv"
REGIONS_OVERRIDE=""
SIZE_MIN=""
SIZE_MAX=""
AZ_FILTER=""
NAME_FILTER=""

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage(){ sed -n '1,60p' "$0" >/dev/null 2>&1 || true; cat <<'USAGE'
Usage:
  get-unattached-ebs.sh [options]
USAGE
exit 0; }

jsonl_to_csv(){
  jq -rs '
    . as $rows
    | (if ($rows|length)==0 then [] else ([$rows[]|keys_unsorted]|add|unique) end) as $cols
    | if ($cols|length)==0 then empty
      else
        ($cols|@csv),
        ( $rows[]? | [ . as $o | $cols[] | ( $o[.] |
            if .==null then "" elif (type=="array" or type=="object") then (tojson) else tostring end
          ) ] | @csv )
      end
  ' < "$1" > "$2"
}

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
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2 ;;
    --jsonl) JSONL_FILE="${2-}"; shift 2 ;;
    --csv)  CSV_FILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --size-min) SIZE_MIN="${2-}"; shift 2 ;;
    --size-max) SIZE_MAX="${2-}"; shift 2 ;;
    --az) AZ_FILTER="${2-}"; shift 2 ;;
    --name-contains) NAME_FILTER="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws; need_cmd jq

# --------------------------- Regions ----------------------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then REGIONS="$REGIONS_OVERRIDE"
else
  echo "Fetching AWS regions (profile: $PROFILE)..."
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi
[[ -n "${REGIONS// }" ]] || die "No regions found."

# --------------------------- Collect ----------------------------
TMP_RAW="$(mktemp -t ebs-unattached.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILT"' EXIT

echo "Scanning unattached EBS volumes across regions..."
for r in $REGIONS; do
  echo "→ $r unattached volumes"
  aws ec2 describe-volumes \
    --region "$r" \
    --profile "$PROFILE" \
    --filters Name=status,Values=available \
    --output json \
  | jq -c --arg region "$r" '.Volumes[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Sanitize & Filter ------------------
TMP_CLEAN="$(mktemp -t ebs-unattached.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true
TMP_FILT="$TMP_CLEAN"

if [[ -n "$SIZE_MIN" ]]; then
  jq --argjson s "$SIZE_MIN" -c 'select((.Size // 0) >= $s)' "$TMP_FILT" > "${TMP_FILT}.szmin" || true
  TMP_FILT="${TMP_FILT}.szmin"
fi

if [[ -n "$SIZE_MAX" ]]; then
  jq --argjson s "$SIZE_MAX" -c 'select((.Size // 0) <= $s)' "$TMP_FILT" > "${TMP_FILT}.szmax" || true
  TMP_FILT="${TMP_FILT}.szmax"
fi

if [[ -n "$AZ_FILTER" ]]; then
  jq --arg q "$AZ_FILTER" -c 'select((.AvailabilityZone // "") | test($q; "i"))' "$TMP_FILT" > "${TMP_FILT}.az" || true
  TMP_FILT="${TMP_FILT}.az"
fi

if [[ -n "$NAME_FILTER" ]]; then
  jq --arg q "$NAME_FILTER" -c 'select( (.Tags[]?.Value // "") | test($q; "i"))' "$TMP_FILT" > "${TMP_FILT}.name" || true
  TMP_FILT="${TMP_FILT}.name"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILT" | wc -l | tr -d '[:space:]')

# --------------------------- Outputs ----------------------------
emit_jsonl(){ : > "$JSONL_FILE"; cat "$TMP_FILT" >> "$JSONL_FILE"; echo "✅ Wrote JSONL: $JSONL_FILE"; }
emit_csv(){ jsonl_to_csv "$TMP_FILT" "$CSV_FILE"; echo "✅ Wrote CSV: $CSV_FILE"; }

pretty_console(){
  echo
  echo "------------------------------------------------------------"
  echo " Unattached EBS Volumes (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"
  echo "Per-region counts (by AZ):"
  if [[ -s "$TMP_FILT" ]]; then
    jq -r '[.Region, (.AvailabilityZone // "unknown")] | @tsv' < "$TMP_FILT" \
    | sort | uniq -c | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi
  echo
  echo "Unattached Volumes:"
  print_objects_console "$TMP_FILT" "Volume"
  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
