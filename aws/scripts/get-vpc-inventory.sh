#!/usr/bin/env bash
# get-vpc-inventory.sh
# Lists VPCs, Internet Gateways, and NAT Gateways across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-vpc-inventory.sh [options]
#
# Options:
#   -p, --profile PROFILE    AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE          console | jsonl | csv | all   (default: console)
#       --regions "r1 r2"    Space-separated region override (default: discover via EC2)
#       --vpcs-jsonl  FILE   JSONL for VPCs (default: vpcs.jsonl)
#       --igw-jsonl   FILE   JSONL for Internet GWs (default: internet-gateways.jsonl)
#       --natgw-jsonl FILE   JSONL for NAT GWs (default: nat-gateways.jsonl)
#       --vpcs-csv    FILE   CSV for VPCs (default: vpcs.csv)
#       --igw-csv     FILE   CSV for Internet GWs (default: internet-gateways.csv)
#       --natgw-csv   FILE   CSV for NAT GWs (default: nat-gateways.csv)
#   -h, --help               Show help
#
# Examples:
#   ./get-vpc-inventory.sh --profile admin-cli-sso
#   ./get-vpc-inventory.sh -p admin-cli-sso -m jsonl
#   ./get-vpc-inventory.sh -p admin-cli-sso -m csv
#   ./get-vpc-inventory.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2"

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
REGIONS_OVERRIDE=""

VPCS_JSONL="vpcs.jsonl"
IGW_JSONL="internet-gateways.jsonl"
NATGW_JSONL="nat-gateways.jsonl"

VPCS_CSV="vpcs.csv"
IGW_CSV="internet-gateways.csv"
NATGW_CSV="nat-gateways.csv"

# --------------------------- Helpers ----------------------------
die() { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-vpc-inventory.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl, $2 = output csv
  # Slurp safely; union headers; arrays/objects => compact JSON, null => empty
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
  # $1 = input jsonl, $2 = label
  local infile="$1" label="$2"
  if [[ -s "$infile" ]]; then
    while IFS= read -r line; do
      echo "  - $label:"
      printf "%s\n" "$line" \
      | jq -r '
          to_entries
          | sort_by(.key)
          | .[]
          | "    \(.key): " + ( .value | if type=="array" or type=="object" then (tojson) else tostring end )
        '
      echo
    done < "$infile"
  else
    echo "  (none)"
  fi
}

# --------------------------- Arg parse --------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;

    --vpcs-jsonl)  VPCS_JSONL="${2-}"; shift 2 ;;
    --igw-jsonl)   IGW_JSONL="${2-}"; shift 2 ;;
    --natgw-jsonl) NATGW_JSONL="${2-}"; shift 2 ;;

    --vpcs-csv)  VPCS_CSV="${2-}"; shift 2 ;;
    --igw-csv)   IGW_CSV="${2-}"; shift 2 ;;
    --natgw-csv) NATGW_CSV="${2-}"; shift 2 ;;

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

# --------------------------- Temp files -------------------------
TMP_VPCS="$(mktemp -t vpcs.XXXXXX.jsonl)"
TMP_IGW="$(mktemp -t igw.XXXXXX.jsonl)"
TMP_NATGW="$(mktemp -t natgw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_VPCS" "$TMP_IGW" "$TMP_NATGW"' EXIT

# --------------------------- Collect ----------------------------
echo "Scanning VPC inventory across regions..."
for r in $REGIONS; do
  echo "-> $r VPCs"
  aws ec2 describe-vpcs --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.Vpcs[]? | . + {Region:$region}' >> "$TMP_VPCS" || true

  echo "-> $r Internet Gateways"
  aws ec2 describe-internet-gateways --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.InternetGateways[]? | . + {Region:$region}' >> "$TMP_IGW" || true

  echo "-> $r NAT Gateways"
  aws ec2 describe-nat-gateways --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.NatGateways[]? | . + {Region:$region}' >> "$TMP_NATGW" || true
done

COUNT_VPCS=$(wc -l < "$TMP_VPCS" | tr -d '[:space:]')
COUNT_IGW=$(wc -l < "$TMP_IGW" | tr -d '[:space:]')
COUNT_NATGW=$(wc -l < "$TMP_NATGW" | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$VPCS_JSONL"; : > "$IGW_JSONL"; : > "$NATGW_JSONL"
  cat "$TMP_VPCS"  >> "$VPCS_JSONL"
  cat "$TMP_IGW"   >> "$IGW_JSONL"
  cat "$TMP_NATGW" >> "$NATGW_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   - $VPCS_JSONL"
  echo "   - $IGW_JSONL"
  echo "   - $NATGW_JSONL"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  jsonl_to_csv "$TMP_VPCS"  "$VPCS_CSV"
  jsonl_to_csv "$TMP_IGW"   "$IGW_CSV"
  jsonl_to_csv "$TMP_NATGW" "$NATGW_CSV"
  echo "✅ Wrote CSV:"
  echo "   - $VPCS_CSV"
  echo "   - $IGW_CSV"
  echo "   - $NATGW_CSV"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " VPC Inventory (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Counts: vpcs=$COUNT_VPCS, internetGateways=$COUNT_IGW, natGateways=$COUNT_NATGW"
  echo "------------------------------------------------------------"

  echo "Per-region counts (VPCs):"
  jq -r '.Region' < "$TMP_VPCS" | sort | uniq -c | awk '{printf "  - %s: %s\n", $2, $1}'
  echo

  echo "VPCs:"
  print_objects_console "$TMP_VPCS" "Vpc"

  echo "Internet Gateways:"
  print_objects_console "$TMP_IGW" "InternetGateway"

  echo "NAT Gateways:"
  print_objects_console "$TMP_NATGW" "NatGateway"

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
