#!/usr/bin/env bash
# get-unassociated-eips.sh
# Lists Elastic IPs across regions (default: only unassociated).
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-unassociated-eips.sh [options]
#
# Options:
#   -p, --profile PROFILE     AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE           console | jsonl | csv | all   (default: console)
#       --jsonl FILE          JSONL output (default: unassociated-eips.jsonl)
#       --csv FILE            CSV output  (default: unassociated-eips.csv)
#       --regions "r1 r2"     Space-separated region override (default: discover via EC2)
#       --all                 Include associated EIPs too (by default we keep only unassociated)
#       --domain VPC|standard Filter by Address.Domain (case-insensitive)
#       --name-contains STR   Filter by any tag value substring (case-insensitive)
#   -h, --help                Show help
#
# Examples:
#   ./get-unassociated-eips.sh --profile admin-cli-sso
#   ./get-unassociated-eips.sh -p admin-cli-sso -m csv
#   ./get-unassociated-eips.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --domain vpc
#
set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="unassociated-eips.jsonl"
CSV_FILE="unassociated-eips.csv"
REGIONS_OVERRIDE=""
ONLY_UNASSOC=1
DOMAIN_FILTER=""
NAME_FILTER=""

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage(){ cat <<'USAGE'
Usage:
  get-unassociated-eips.sh [options]

Notes:
- By default, only unassociated EIPs are included (no AssociationId/InstanceId/NetworkInterfaceId).
- Use --all to include associated EIPs as well.
USAGE
exit 0; }

jsonl_to_csv(){
  jq -rs '
    . as $rows
    | (if ($rows|length)==0 then [] else ([$rows[]|keys_unsorted] | add | unique) end) as $cols
    | if ($cols|length)==0
      then empty
      else
        ($cols | @csv),
        ( $rows[]?
          | [ . as $o | $cols[]
              | ( $o[.] |
                  if .==null then ""
                  elif (type=="array" or type=="object") then (tojson)
                  else tostring end
                )
            ] | @csv )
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
          | "    \(.key): " + ( .value
              | if type=="array" or type=="object" then (tojson) else tostring end )'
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
    --all) ONLY_UNASSOC=0; shift ;;
    --domain) DOMAIN_FILTER="${2-}"; shift 2 ;;
    --name-contains) NAME_FILTER="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws; need_cmd jq

# --------------------------- Regions ----------------------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  echo "Fetching list of AWS regions (profile: $PROFILE)..."
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi
[[ -n "${REGIONS// }" ]] || die "No regions found."

# --------------------------- Collect ----------------------------
TMP_RAW="$(mktemp -t eips.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILT"' EXIT

echo "Scanning Elastic IPs across regions..."
for r in $REGIONS; do
  echo "→ $r Elastic IPs"
  aws ec2 describe-addresses \
    --region "$r" \
    --profile "$PROFILE" \
    --output json \
  | jq -c --arg region "$r" '.Addresses[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Sanitize ---------------------------
TMP_CLEAN="$(mktemp -t eips.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

# --------------------------- Filters ----------------------------
TMP_FILT="$TMP_CLEAN"

# Default: keep only unassociated
if [[ $ONLY_UNASSOC -eq 1 ]]; then
  jq -c '
    select(
      ( .AssociationId // null ) == null
      and ( .NetworkInterfaceId // null ) == null
      and ( .InstanceId // null ) == null
    )
  ' "$TMP_FILT" > "${TMP_FILT}.unassoc" || true
  TMP_FILT="${TMP_FILT}.unassoc"
fi

# Domain filter (VPC | standard)
if [[ -n "$DOMAIN_FILTER" ]]; then
  dom="$(printf '%s' "$DOMAIN_FILTER" | awk '{print tolower($0)}')"
  jq --arg d "$dom" -c '
    select( (.Domain // "" | ascii_downcase) == $d )
  ' "$TMP_FILT" > "${TMP_FILT}.dom" || true
  TMP_FILT="${TMP_FILT}.dom"
fi

# Tag value substring match (any tag value)
if [[ -n "$NAME_FILTER" ]]; then
  jq --arg q "$NAME_FILTER" -c '
    select( [ .Tags[]?.Value | strings | test($q; "i") ] | any )
  ' "$TMP_FILT" > "${TMP_FILT}.name" || true
  TMP_FILT="${TMP_FILT}.name"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILT" | wc -l | tr -d '[:space:]')

# --------------------------- Outputs ----------------------------
emit_jsonl(){ : > "$JSONL_FILE"; cat "$TMP_FILT" >> "$JSONL_FILE"; echo "✅ Wrote JSONL: $JSONL_FILE"; }
emit_csv(){ jsonl_to_csv "$TMP_FILT" "$CSV_FILE"; echo "✅ Wrote CSV: $CSV_FILE"; }

pretty_console(){
  echo
  echo "------------------------------------------------------------"
  echo " Elastic IPs (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}  (showing $( [[ $ONLY_UNASSOC -eq 1 ]] && echo "unassociated only" || echo "all" ))"
  echo "------------------------------------------------------------"
  echo "Per-region counts (by domain):"
  if [[ -s "$TMP_FILT" ]]; then
    jq -r '[.Region, (.Domain // "unknown")] | @tsv' < "$TMP_FILT" \
    | sort | uniq -c | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi
  echo
  echo "Elastic IPs:"
  print_objects_console "$TMP_FILT" "ElasticIP"
  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
