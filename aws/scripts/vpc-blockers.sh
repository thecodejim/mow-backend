#!/usr/bin/env bash
# vpc-blockers.sh
# Show what still exists in a VPC (by VPC ID) so you know what will be removed.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./vpc-blockers.sh --profile <aws-profile> --region <region> --vpc <vpc-id> [--mode console|jsonl|csv|all]
#
# Examples:
#   ./vpc-blockers.sh --profile admin-cli-sso --region us-east-1 --vpc vpc-0123456789abcdef0
#   ./vpc-blockers.sh -p admin-cli-sso -r us-west-2 -v vpc-abc123 -m all
#
# Notes:
# - Required flags: --profile, --region, --vpc
# - JSONL/CSV outputs are written per resource type.

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"  # console | jsonl | csv | all
PROFILE=""
REGION=""
VPC_ID=""
INCLUDE_EC2=0

# Output filenames
OUT_DIR="."
VPC_JSONL="$OUT_DIR/vpc.jsonl"
SUBNETS_JSONL="$OUT_DIR/vpc-subnets.jsonl"
RT_JSONL="$OUT_DIR/vpc-route-tables.jsonl"
NACL_JSONL="$OUT_DIR/vpc-network-acls.jsonl"
SG_JSONL="$OUT_DIR/vpc-security-groups.jsonl"
IGW_JSONL="$OUT_DIR/vpc-internet-gateways.jsonl"
NATGW_JSONL="$OUT_DIR/vpc-nat-gateways.jsonl"
VPCENDP_JSONL="$OUT_DIR/vpc-endpoints.jsonl"
ENI_JSONL="$OUT_DIR/vpc-network-interfaces.jsonl"
ELBV2_JSONL="$OUT_DIR/vpc-elbv2.jsonl"
ELB_JSONL="$OUT_DIR/vpc-elb-classic.jsonl"
EC2_JSONL="$OUT_DIR/vpc-ec2-instances.jsonl"   # only if --include-ec2

# CSV counterparts
VPC_CSV="${VPC_JSONL%.jsonl}.csv"
SUBNETS_CSV="${SUBNETS_JSONL%.jsonl}.csv"
RT_CSV="${RT_JSONL%.jsonl}.csv"
NACL_CSV="${NACL_JSONL%.jsonl}.csv"
SG_CSV="${SG_JSONL%.jsonl}.csv"
IGW_CSV="${IGW_JSONL%.jsonl}.csv"
NATGW_CSV="${NATGW_JSONL%.jsonl}.csv"
VPCENDP_CSV="${VPCENDP_JSONL%.jsonl}.csv"
ENI_CSV="${ENI_JSONL%.jsonl}.csv"
ELBV2_CSV="${ELBV2_JSONL%.jsonl}.csv"
ELB_CSV="${ELB_JSONL%.jsonl}.csv"
EC2_CSV="${EC2_JSONL%.jsonl}.csv"

# --------------------------- Helpers ----------------------------
die(){ echo "Error: $*" >&2; exit 1; }
need_cmd(){ command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
jsonl_to_csv(){
  # $1 in-jsonl, $2 out-csv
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
                  elif (type=="array" or type=="object") then (tojson) else tostring end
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

usage(){
  cat <<'USAGE'
Usage:
  vpc-blockers.sh --profile <aws-profile> --region <region> --vpc <vpc-id> [--mode console|jsonl|csv|all] [--include-ec2]

Required:
  -p, --profile PROFILE
  -r, --region  REGION
  -v, --vpc     VPC_ID

Optional:
  -m, --mode MODE         console | jsonl | csv | all   (default: console)
      --include-ec2      Also list EC2 instances in the VPC

Examples:
  ./vpc-blockers.sh -p admin-cli-sso -r us-east-1 -v vpc-0123 -m all
USAGE
  exit 0
}

# --------------------------- Arg parse --------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -r|--region)  REGION="${2-}"; shift 2 ;;
    -v|--vpc)     VPC_ID="${2-}"; shift 2 ;;
    -m|--mode)    OUTPUT_MODE="${2-}"; shift 2 ;;
    --include-ec2) INCLUDE_EC2=1; shift ;;
    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "Missing --profile"
[[ -n "$REGION"  ]] || die "Missing --region"
[[ -n "$VPC_ID"  ]] || die "Missing --vpc"
need_cmd aws; need_cmd jq

echo "Profile: $PROFILE  Region: $REGION  VPC: $VPC_ID"

# --------------------------- Temp files -------------------------
TMP_VPC="$(mktemp -t vpc.XXXXXX.jsonl)"
TMP_SUBNETS="$(mktemp -t vpc-subnets.XXXXXX.jsonl)"
TMP_RT="$(mktemp -t vpc-rt.XXXXXX.jsonl)"
TMP_NACL="$(mktemp -t vpc-nacl.XXXXXX.jsonl)"
TMP_SG="$(mktemp -t vpc-sg.XXXXXX.jsonl)"
TMP_IGW="$(mktemp -t vpc-igw.XXXXXX.jsonl)"
TMP_NATGW="$(mktemp -t vpc-natgw.XXXXXX.jsonl)"
TMP_VPCENDP="$(mktemp -t vpc-endp.XXXXXX.jsonl)"
TMP_ENI="$(mktemp -t vpc-eni.XXXXXX.jsonl)"
TMP_ELBV2="$(mktemp -t vpc-elbv2.XXXXXX.jsonl)"
TMP_ELB="$(mktemp -t vpc-elb.XXXXXX.jsonl)"
TMP_EC2="$(mktemp -t vpc-ec2.XXXXXX.jsonl)"
trap 'rm -f "$TMP_VPC" "$TMP_SUBNETS" "$TMP_RT" "$TMP_NACL" "$TMP_SG" "$TMP_IGW" "$TMP_NATGW" "$TMP_VPCENDP" "$TMP_ENI" "$TMP_ELBV2" "$TMP_ELB" "$TMP_EC2"' EXIT

# --------------------------- Collect ----------------------------
echo "VPC basic info..."
aws ec2 describe-vpcs \
  --vpc-ids "$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg region "$REGION" '.Vpcs[]? | . + {Region:$region}' >> "$TMP_VPC" || true

echo "Subnets..."
aws ec2 describe-subnets \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.Subnets[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_SUBNETS" || true

echo "Route tables..."
aws ec2 describe-route-tables \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.RouteTables[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_RT" || true

echo "Network ACLs..."
aws ec2 describe-network-acls \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.NetworkAcls[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_NACL" || true

echo "Security groups..."
aws ec2 describe-security-groups \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.SecurityGroups[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_SG" || true

echo "Internet gateways..."
aws ec2 describe-internet-gateways \
  --filters "Name=attachment.vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg r "$REGION" '.InternetGateways[]? | . + {Region:$r}' >> "$TMP_IGW" || true

echo "NAT gateways..."
aws ec2 describe-nat-gateways \
  --filter "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.NatGateways[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_NATGW" || true

echo "VPC endpoints..."
aws ec2 describe-vpc-endpoints \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.VpcEndpoints[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_VPCENDP" || true

echo "Network interfaces (ENIs)..."
aws ec2 describe-network-interfaces \
  --filters "Name=vpc-id,Values=$VPC_ID" \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" --arg r "$REGION" '.NetworkInterfaces[]? | . + {VpcId:$v, Region:$r}' >> "$TMP_ENI" || true

echo "ELBv2 (ALB/NLB)..."
aws elbv2 describe-load-balancers \
  --region "$REGION" --profile "$PROFILE" --output json \
| jq -c --arg v "$VPC_ID" '.LoadBalancers[]? | select(.VpcId == $v)' >> "$TMP_ELBV2" || true

echo "Classic ELB..."
aws elb describe-load-balancers \
  --region "$REGION" --profile "$PROFILE" --output json 2>/dev/null \
| jq -c --arg v "$VPC_ID" '.LoadBalancerDescriptions[]? | select(.VPCId == $v)' >> "$TMP_ELB" || true

if [[ $INCLUDE_EC2 -eq 1 ]]; then
  echo "EC2 Instances (optional)..."
  aws ec2 describe-instances \
    --filters "Name=vpc-id,Values=$VPC_ID" \
    --region "$REGION" --profile "$PROFILE" --output json \
  | jq -c --arg v "$VPC_ID" --arg r "$REGION" '
      .Reservations[]?.Instances[]?
      | . + {VpcId:$v, Region:$r}
    ' >> "$TMP_EC2" || true
fi

# --------------------------- Counts -----------------------------
count_jsonl(){ jq -c 'select(type=="object")' "$1" 2>/dev/null | wc -l | tr -d '[:space:]'; }

C_VPC=$(count_jsonl "$TMP_VPC")
C_SUBNETS=$(count_jsonl "$TMP_SUBNETS")
C_RT=$(count_jsonl "$TMP_RT")
C_NACL=$(count_jsonl "$TMP_NACL")
C_SG=$(count_jsonl "$TMP_SG")
C_IGW=$(count_jsonl "$TMP_IGW")
C_NATGW=$(count_jsonl "$TMP_NATGW")
C_VPCENDP=$(count_jsonl "$TMP_VPCENDP")
C_ENI=$(count_jsonl "$TMP_ENI")
C_ELBV2=$(count_jsonl "$TMP_ELBV2")
C_ELB=$(count_jsonl "$TMP_ELB")
C_EC2=$(count_jsonl "$TMP_EC2")

# --------------------------- Emit JSONL -------------------------
emit_jsonl(){
  : > "$VPC_JSONL";      cat "$TMP_VPC"      >> "$VPC_JSONL"
  : > "$SUBNETS_JSONL";  cat "$TMP_SUBNETS"  >> "$SUBNETS_JSONL"
  : > "$RT_JSONL";       cat "$TMP_RT"       >> "$RT_JSONL"
  : > "$NACL_JSONL";     cat "$TMP_NACL"     >> "$NACL_JSONL"
  : > "$SG_JSONL";       cat "$TMP_SG"       >> "$SG_JSONL"
  : > "$IGW_JSONL";      cat "$TMP_IGW"      >> "$IGW_JSONL"
  : > "$NATGW_JSONL";    cat "$TMP_NATGW"    >> "$NATGW_JSONL"
  : > "$VPCENDP_JSONL";  cat "$TMP_VPCENDP"  >> "$VPCENDP_JSONL"
  : > "$ENI_JSONL";      cat "$TMP_ENI"      >> "$ENI_JSONL"
  : > "$ELBV2_JSONL";    cat "$TMP_ELBV2"    >> "$ELBV2_JSONL"
  : > "$ELB_JSONL";      cat "$TMP_ELB"      >> "$ELB_JSONL"
  if [[ $INCLUDE_EC2 -eq 1 ]]; then : > "$EC2_JSONL"; cat "$TMP_EC2" >> "$EC2_JSONL"; fi

  echo "✅ Wrote JSONL files:"
  printf "  - %s\n" "$VPC_JSONL" "$SUBNETS_JSONL" "$RT_JSONL" "$NACL_JSONL" "$SG_JSONL" "$IGW_JSONL" "$NATGW_JSONL" "$VPCENDP_JSONL" "$ENI_JSONL" "$ELBV2_JSONL" "$ELB_JSONL"
  if [[ $INCLUDE_EC2 -eq 1 ]]; then echo "  - $EC2_JSONL"; fi
}

# --------------------------- Emit CSV ---------------------------
emit_csv(){
  [[ -s "$VPC_JSONL"      || -s "$TMP_VPC"      ]] && jsonl_to_csv "${VPC_JSONL:-$TMP_VPC}"          "$VPC_CSV" || true
  [[ -s "$SUBNETS_JSONL"  || -s "$TMP_SUBNETS"  ]] && jsonl_to_csv "${SUBNETS_JSONL:-$TMP_SUBNETS}"  "$SUBNETS_CSV" || true
  [[ -s "$RT_JSONL"       || -s "$TMP_RT"       ]] && jsonl_to_csv "${RT_JSONL:-$TMP_RT}"            "$RT_CSV" || true
  [[ -s "$NACL_JSONL"     || -s "$TMP_NACL"     ]] && jsonl_to_csv "${NACL_JSONL:-$TMP_NACL}"        "$NACL_CSV" || true
  [[ -s "$SG_JSONL"       || -s "$TMP_SG"       ]] && jsonl_to_csv "${SG_JSONL:-$TMP_SG}"            "$SG_CSV" || true
  [[ -s "$IGW_JSONL"      || -s "$TMP_IGW"      ]] && jsonl_to_csv "${IGW_JSONL:-$TMP_IGW}"          "$IGW_CSV" || true
  [[ -s "$NATGW_JSONL"    || -s "$TMP_NATGW"    ]] && jsonl_to_csv "${NATGW_JSONL:-$TMP_NATGW}"      "$NATGW_CSV" || true
  [[ -s "$VPCENDP_JSONL"  || -s "$TMP_VPCENDP"  ]] && jsonl_to_csv "${VPCENDP_JSONL:-$TMP_VPCENDP}"  "$VPCENDP_CSV" || true
  [[ -s "$ENI_JSONL"      || -s "$TMP_ENI"      ]] && jsonl_to_csv "${ENI_JSONL:-$TMP_ENI}"          "$ENI_CSV" || true
  [[ -s "$ELBV2_JSONL"    || -s "$TMP_ELBV2"    ]] && jsonl_to_csv "${ELBV2_JSONL:-$TMP_ELBV2}"      "$ELBV2_CSV" || true
  [[ -s "$ELB_JSONL"      || -s "$TMP_ELB"      ]] && jsonl_to_csv "${ELB_JSONL:-$TMP_ELB}"          "$ELB_CSV" || true
  if [[ $INCLUDE_EC2 -eq 1 ]]; then
    [[ -s "$EC2_JSONL" || -s "$TMP_EC2" ]] && jsonl_to_csv "${EC2_JSONL:-$TMP_EC2}" "$EC2_CSV" || true
  fi

  echo "✅ Wrote CSV files (where data existed)."
}

# --------------------------- Console ----------------------------
pretty_console(){
  echo
  echo "------------------------------------------------------------"
  echo " VPC Blockers (profile: $PROFILE)"
  echo " Region: $REGION    VPC: $VPC_ID"
  echo " Counts:"
  printf "   vpc=%s subnets=%s rts=%s nacls=%s sgs=%s igw=%s natgws=%s endpoints=%s enis=%s elbv2=%s elb-classic=%s" \
    "${C_VPC:-0}" "${C_SUBNETS:-0}" "${C_RT:-0}" "${C_NACL:-0}" "${C_SG:-0}" "${C_IGW:-0}" "${C_NATGW:-0}" "${C_VPCENDP:-0}" "${C_ENI:-0}" "${C_ELBV2:-0}" "${C_ELB:-0}"
  if [[ $INCLUDE_EC2 -eq 1 ]]; then printf " ec2=%s" "${C_EC2:-0}"; fi
  echo
  echo "------------------------------------------------------------"

  echo "VPC:"
  print_objects_console "$TMP_VPC" "Vpc"

  echo "Subnets:"
  print_objects_console "$TMP_SUBNETS" "Subnet"

  echo "Route Tables:"
  print_objects_console "$TMP_RT" "RouteTable"

  echo "Network ACLs:"
  print_objects_console "$TMP_NACL" "NetworkAcl"

  echo "Security Groups:"
  print_objects_console "$TMP_SG" "SecurityGroup"

  echo "Internet Gateways:"
  print_objects_console "$TMP_IGW" "InternetGateway"

  echo "NAT Gateways:"
  print_objects_console "$TMP_NATGW" "NatGateway"

  echo "VPC Endpoints:"
  print_objects_console "$TMP_VPCENDP" "VpcEndpoint"

  echo "Network Interfaces (ENI):"
  print_objects_console "$TMP_ENI" "NetworkInterface"

  echo "ELBv2 (ALB/NLB):"
  print_objects_console "$TMP_ELBV2" "ELBv2"

  echo "Classic ELB:"
  print_objects_console "$TMP_ELB" "ClassicELB"

  if [[ $INCLUDE_EC2 -eq 1 ]]; then
    echo "EC2 Instances:"
    print_objects_console "$TMP_EC2" "Instance"
  fi

  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

# --------------------------- Dispatch ---------------------------
case "$OUTPUT_MODE" in
  console)
    pretty_console
    ;;
  jsonl)
    emit_jsonl
    ;;
  csv)
    # Write JSONL next to CSV for traceability
    emit_jsonl
    echo
    emit_csv
    ;;
  all)
    pretty_console
    echo
    emit_jsonl
    echo
    emit_csv
    ;;
  *)
    die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)"
    ;;
esac
