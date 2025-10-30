#!/usr/bin/env bash
# get-all-eips.sh
# Lists ALL Elastic IPs across regions (associated + unassociated).
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-all-eips.sh [options]
#
# Options:
#   -p, --profile PROFILE     AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE           console | jsonl | csv | all   (default: console)
#       --jsonl FILE          JSONL output (default: all-eips.jsonl)
#       --csv FILE            CSV output  (default: all-eips.csv)
#       --regions "r1 r2"     Space-separated region override (default: discover via EC2)
#   # Optional post-filters (off by default; you still get **all** EIPs unless you use these):
#       --only-unassociated   Keep only unassociated EIPs
#       --only-associated     Keep only associated EIPs
#       --domain VPC|standard Filter by Address.Domain
#       --name-contains STR   Filter by any tag value substring (case-insensitive)
#   -h, --help                Show help
#
# Examples:
#   ./get-all-eips.sh --profile admin-cli-sso
#   ./get-all-eips.sh -p admin-cli-sso -m csv
#   ./get-all-eips.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2"
#   ./get-all-eips.sh -p admin-cli-sso --only-unassociated --domain vpc
#
set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="all-eips.jsonl"
CSV_FILE="all-eips.csv"
REGIONS_OVERRIDE=""

ONLY_UNASSOC=0
ONLY_ASSOC=0
DOMAIN_FILTER=""
NAME_FILTER=""

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage(){ cat <<'USAGE'
Usage:
  get-all-eips.sh [options]

Notes:
- By default, this lists ALL EIPs (associated + unassociated). Use --only-unassociated or --only-associated to filter.
USAGE
exit 0; }

jsonl_to_csv(){
  jq -rs '
    . as $rows
    | (if ($rows|length)==0 then [] else ([$rows[]|keys_unsorted] | add | unique) end) as $cols
    | if ($cols|length)==0 then empty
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

    --only-unassociated) ONLY_UNASSOC=1; shift ;;
    --only-associated)   ONLY_ASSOC=1;  shift ;;
    --domain) DOMAIN_FILTER="${2-}"; shift 2 ;;
    --name-contains) NAME_FILTER="${2-}"; shift 2 ;;

    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

if [[ $ONLY_UNASSOC -eq 1 && $ONLY_ASSOC -eq 1 ]]; then
  die "Choose only one: --only-unassociated OR --only-associated"
fi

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
TMP_RAW="$(mktemp -t all-eips.raw.XXXXXX.jsonl)"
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
TMP_CLEAN="$(mktemp -t all-eips.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

# --------------------------- Filters (optional) -----------------
TMP_FILT="$TMP_CLEAN"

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

if [[ $ONLY_ASSOC -eq 1 ]]; then
  jq -c '
    select(
      ( .AssociationId // null ) != null
      or   ( .NetworkInterfaceId // null ) != null
      or   ( .InstanceId // null ) != null
    )
  ' "$TMP_FILT" > "${TMP_FILT}.assoc" || true
  TMP_FILT="${TMP_FILT}.assoc"
fi

if [[ -n "$DOMAIN_FILTER" ]]; then
  dom="$(printf '%s' "$DOMAIN_FILTER" | awk '{print tolower($0)}')"
  jq --arg d "$dom" -c 'select( (.Domain // "" | ascii_downcase) == $d )' "$TMP_FILT" > "${TMP_FILT}.dom" || true
  TMP_FILT="${TMP_FILT}.dom"
fi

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
  echo " All Elastic IPs (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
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
