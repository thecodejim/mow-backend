#!/usr/bin/env bash
# get-ec2-network-details.sh
# Enumerates Subnets, RouteTables, NetworkAcls, DhcpOptions, and NetworkInterfaces across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-ec2-network-details.sh [options]
#
# Options:
#   -p, --profile PROFILE          AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE                console | jsonl | csv | all   (default: console)
#       --regions "r1 r2"          Space-separated region override (default: discover via EC2)
#       --subnets-jsonl  FILE      JSONL for subnets (default: ec2-subnets.jsonl)
#       --rts-jsonl      FILE      JSONL for route tables (default: ec2-route-tables.jsonl)
#       --nacls-jsonl    FILE      JSONL for NACLs (default: ec2-network-acls.jsonl)
#       --dhcp-jsonl     FILE      JSONL for DHCP options (default: ec2-dhcp-options.jsonl)
#       --enis-jsonl     FILE      JSONL for ENIs (default: ec2-network-interfaces.jsonl)
#       --subnets-csv    FILE      CSV for subnets (default: ec2-subnets.csv)
#       --rts-csv        FILE      CSV for route tables (default: ec2-route-tables.csv)
#       --nacls-csv      FILE      CSV for NACLs (default: ec2-network-acls.csv)
#       --dhcp-csv       FILE      CSV for DHCP options (default: ec2-dhcp-options.csv)
#       --enis-csv       FILE      CSV for ENIs (default: ec2-network-interfaces.csv)
#   -h, --help                     Show help
#
# Examples:
#   ./get-ec2-network-details.sh --profile admin-cli-sso
#   ./get-ec2-network-details.sh -p admin-cli-sso -m jsonl
#   ./get-ec2-network-details.sh -p admin-cli-sso -m csv
#   ./get-ec2-network-details.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2"

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
REGIONS_OVERRIDE=""

SUBNETS_JSONL="ec2-subnets.jsonl"
RTS_JSONL="ec2-route-tables.jsonl"
NACLS_JSONL="ec2-network-acls.jsonl"
DHCP_JSONL="ec2-dhcp-options.jsonl"
ENIS_JSONL="ec2-network-interfaces.jsonl"

SUBNETS_CSV="ec2-subnets.csv"
RTS_CSV="ec2-route-tables.csv"
NACLS_CSV="ec2-network-acls.csv"
DHCP_CSV="ec2-dhcp-options.csv"
ENIS_CSV="ec2-network-interfaces.csv"

# --------------------------- Helpers ----------------------------
die() { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-ec2-network-details.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl, $2 = output csv
  # Slurp JSONL safely; union headers; arrays/objects => compact JSON, null => empty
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
  # $1 = input jsonl, $2 = label (e.g., "Subnet")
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

    --subnets-jsonl) SUBNETS_JSONL="${2-}"; shift 2 ;;
    --rts-jsonl)     RTS_JSONL="${2-}"; shift 2 ;;
    --nacls-jsonl)   NACLS_JSONL="${2-}"; shift 2 ;;
    --dhcp-jsonl)    DHCP_JSONL="${2-}"; shift 2 ;;
    --enis-jsonl)    ENIS_JSONL="${2-}"; shift 2 ;;

    --subnets-csv) SUBNETS_CSV="${2-}"; shift 2 ;;
    --rts-csv)     RTS_CSV="${2-}"; shift 2 ;;
    --nacls-csv)   NACLS_CSV="${2-}"; shift 2 ;;
    --dhcp-csv)    DHCP_CSV="${2-}"; shift 2 ;;
    --enis-csv)    ENIS_CSV="${2-}"; shift 2 ;;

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
TMP_SUBNETS="$(mktemp -t ec2-subnets.XXXXXX.jsonl)"
TMP_RTS="$(mktemp -t ec2-rts.XXXXXX.jsonl)"
TMP_NACLS="$(mktemp -t ec2-nacls.XXXXXX.jsonl)"
TMP_DHCP="$(mktemp -t ec2-dhcp.XXXXXX.jsonl)"
TMP_ENIS="$(mktemp -t ec2-enis.XXXXXX.jsonl)"
trap 'rm -f "$TMP_SUBNETS" "$TMP_RTS" "$TMP_NACLS" "$TMP_DHCP" "$TMP_ENIS"' EXIT

# --------------------------- Collect ----------------------------
echo "Scanning EC2 networking across regions..."
for r in $REGIONS; do
  echo "-> $r subnets"
  aws ec2 describe-subnets --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.Subnets[]? | . + {Region:$region}' >> "$TMP_SUBNETS" || true

  echo "-> $r route tables"
  aws ec2 describe-route-tables --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.RouteTables[]? | . + {Region:$region}' >> "$TMP_RTS" || true

  echo "-> $r network ACLs"
  aws ec2 describe-network-acls --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.NetworkAcls[]? | . + {Region:$region}' >> "$TMP_NACLS" || true

  echo "-> $r DHCP options"
  aws ec2 describe-dhcp-options --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.DhcpOptions[]? | . + {Region:$region}' >> "$TMP_DHCP" || true

  echo "-> $r network interfaces"
  aws ec2 describe-network-interfaces --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.NetworkInterfaces[]? | . + {Region:$region}' >> "$TMP_ENIS" || true
done

COUNT_SUBNETS=$(wc -l < "$TMP_SUBNETS" | tr -d '[:space:]')
COUNT_RTS=$(wc -l < "$TMP_RTS" | tr -d '[:space:]')
COUNT_NACLS=$(wc -l < "$TMP_NACLS" | tr -d '[:space:]')
COUNT_DHCP=$(wc -l < "$TMP_DHCP" | tr -d '[:space:]')
COUNT_ENIS=$(wc -l < "$TMP_ENIS" | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$SUBNETS_JSONL"; : > "$RTS_JSONL"; : > "$NACLS_JSONL"; : > "$DHCP_JSONL"; : > "$ENIS_JSONL"
  cat "$TMP_SUBNETS" >> "$SUBNETS_JSONL"
  cat "$TMP_RTS"     >> "$RTS_JSONL"
  cat "$TMP_NACLS"   >> "$NACLS_JSONL"
  cat "$TMP_DHCP"    >> "$DHCP_JSONL"
  cat "$TMP_ENIS"    >> "$ENIS_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   • $SUBNETS_JSONL"
  echo "   • $RTS_JSONL"
  echo "   • $NACLS_JSONL"
  echo "   • $DHCP_JSONL"
  echo "   • $ENIS_JSONL"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  jsonl_to_csv "$TMP_SUBNETS" "$SUBNETS_CSV"
  jsonl_to_csv "$TMP_RTS"     "$RTS_CSV"
  jsonl_to_csv "$TMP_NACLS"   "$NACLS_CSV"
  jsonl_to_csv "$TMP_DHCP"    "$DHCP_CSV"
  jsonl_to_csv "$TMP_ENIS"    "$ENIS_CSV"
  echo "✅ Wrote CSV:"
  echo "   • $SUBNETS_CSV"
  echo "   • $RTS_CSV"
  echo "   • $NACLS_CSV"
  echo "   • $DHCP_CSV"
  echo "   • $ENIS_CSV"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " EC2 Network Details (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Counts: subnets=$COUNT_SUBNETS, routeTables=$COUNT_RTS, nacls=$COUNT_NACLS, dhcpOptions=$COUNT_DHCP, enis=$COUNT_ENIS"
  echo "------------------------------------------------------------"

  echo "Per-region counts (subnets):"
  jq -r '.Region' < "$TMP_SUBNETS" | sort | uniq -c | awk '{printf "  - %s: %s\n", $2, $1}'
  echo

  echo "Subnets:"
  print_objects_console "$TMP_SUBNETS" "Subnet"

  echo "Route Tables:"
  print_objects_console "$TMP_RTS" "RouteTable"

  echo "Network ACLs:"
  print_objects_console "$TMP_NACLS" "NetworkAcl"

  echo "DHCP Options:"
  print_objects_console "$TMP_DHCP" "DhcpOptions"

  echo "Network Interfaces:"
  print_objects_console "$TMP_ENIS" "NetworkInterface"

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
