#!/usr/bin/env bash
# get-elb-inventory.sh
# Lists ELBv2 (ALB/NLB), Target Groups, and Classic ELBs across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-elb-inventory.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#       --elbv2-jsonl   FILE     JSONL for ELBv2 load balancers (default: elbv2-load-balancers.jsonl)
#       --tg-jsonl      FILE     JSONL for target groups (default: elbv2-target-groups.jsonl)
#       --classic-jsonl FILE     JSONL for classic ELBs (default: elb-classic.jsonl)
#       --elbv2-csv     FILE     CSV for ELBv2 load balancers (default: elbv2-load-balancers.csv)
#       --tg-csv        FILE     CSV for target groups (default: elbv2-target-groups.csv)
#       --classic-csv   FILE     CSV for classic ELBs (default: elb-classic.csv)
#       --include-attributes     Include ELBv2 and Target Group attributes (extra API calls)
#   -h, --help                   Show help
#
# Examples:
#   ./get-elb-inventory.sh --profile admin-cli-sso
#   ./get-elb-inventory.sh -p admin-cli-sso -m jsonl
#   ./get-elb-inventory.sh -p admin-cli-sso -m csv
#   ./get-elb-inventory.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --include-attributes

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # env or --profile
REGIONS_OVERRIDE=""
INC_ATTRS=0

ELBV2_JSONL="elbv2-load-balancers.jsonl"
TG_JSONL="elbv2-target-groups.jsonl"
CLASSIC_JSONL="elb-classic.jsonl"

ELBV2_CSV="elbv2-load-balancers.csv"
TG_CSV="elbv2-target-groups.csv"
CLASSIC_CSV="elb-classic.csv"

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-elb-inventory.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --include-attributes
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl (only objects), $2 = output csv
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
  # $1 = input jsonl (only objects), $2 = label string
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
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;

    --elbv2-jsonl)   ELBV2_JSONL="${2-}"; shift 2 ;;
    --tg-jsonl)      TG_JSONL="${2-}"; shift 2 ;;
    --classic-jsonl) CLASSIC_JSONL="${2-}"; shift 2 ;;

    --elbv2-csv)   ELBV2_CSV="${2-}"; shift 2 ;;
    --tg-csv)      TG_CSV="${2-}"; shift 2 ;;
    --classic-csv) CLASSIC_CSV="${2-}"; shift 2 ;;

    --include-attributes) INC_ATTRS=1; shift ;;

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
TMP_ELBV2_RAW="$(mktemp -t elbv2.raw.XXXXXX.jsonl)"
TMP_TG_RAW="$(mktemp -t tg.raw.XXXXXX.jsonl)"
TMP_CLASSIC_RAW="$(mktemp -t elbclassic.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_ELBV2_RAW" "$TMP_TG_RAW" "$TMP_CLASSIC_RAW" "$TMP_ELBV2" "$TMP_TG" "$TMP_CLASSIC"' EXIT

# --------------------------- Collect ----------------------------
echo "Scanning ELB inventory across regions..."
for r in $REGIONS; do
  echo "-> $r ELBv2"
  aws elbv2 describe-load-balancers --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.LoadBalancers[]? | . + {Region:$region}' >> "$TMP_ELBV2_RAW" || true

  echo "-> $r Target Groups"
  aws elbv2 describe-target-groups --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.TargetGroups[]? | . + {Region:$region}' >> "$TMP_TG_RAW" || true

  echo "-> $r Classic ELBs"
  aws elb describe-load-balancers --region "$r" --profile "$PROFILE" --output json 2>/dev/null \
  | jq -c --arg region "$r" '.LoadBalancerDescriptions[]? | . + {Region:$region}' >> "$TMP_CLASSIC_RAW" || true
done

# --------------------------- Optional enrichment ----------------
if [[ $INC_ATTRS -eq 1 ]]; then
  echo "Enriching with ELBv2 attributes..."
  if [[ -s "$TMP_ELBV2_RAW" ]]; then
    while IFS= read -r line; do
      arn="$(jq -r '.LoadBalancerArn // empty' <<< "$line")"
      region="$(jq -r '.Region // empty' <<< "$line")"
      if [[ -n "$arn" && -n "$region" ]]; then
        attrs="$(aws elbv2 describe-load-balancer-attributes --load-balancer-arn "$arn" --region "$region" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        printf '%s\n' "$line" \
        | jq -c --argjson a "$attrs" '. + {Attributes: ($a.Attributes // [])}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c 'select(type=="object")' "$TMP_ELBV2_RAW") > "${TMP_ELBV2_RAW}.attr" || true
    mv "${TMP_ELBV2_RAW}.attr" "$TMP_ELBV2_RAW"
  fi

  if [[ -s "$TMP_TG_RAW" ]]; then
    while IFS= read -r line; do
      tg_arn="$(jq -r '.TargetGroupArn // empty' <<< "$line")"
      region="$(jq -r '.Region // empty' <<< "$line")"
      if [[ -n "$tg_arn" && -n "$region" ]]; then
        tga="$(aws elbv2 describe-target-group-attributes --target-group-arn "$tg_arn" --region "$region" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        printf '%s\n' "$line" \
        | jq -c --argjson a "$tga" '. + {Attributes: ($a.Attributes // [])}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c 'select(type=="object")' "$TMP_TG_RAW") > "${TMP_TG_RAW}.attr" || true
    mv "${TMP_TG_RAW}.attr" "$TMP_TG_RAW"
  fi
fi

# --------------------------- Sanitize ---------------------------
TMP_ELBV2="$(mktemp -t elbv2.clean.XXXXXX.jsonl)"
TMP_TG="$(mktemp -t tg.clean.XXXXXX.jsonl)"
TMP_CLASSIC="$(mktemp -t elbclassic.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_ELBV2_RAW" > "$TMP_ELBV2" || true
jq -c 'select(type=="object")' "$TMP_TG_RAW" > "$TMP_TG" || true
jq -c 'select(type=="object")' "$TMP_CLASSIC_RAW" > "$TMP_CLASSIC" || true

COUNT_ELBV2=$(jq -c 'select(type=="object")' "$TMP_ELBV2" | wc -l | tr -d '[:space:]')
COUNT_TG=$(jq -c 'select(type=="object")' "$TMP_TG" | wc -l | tr -d '[:space:]')
COUNT_CLASSIC=$(jq -c 'select(type=="object")' "$TMP_CLASSIC" | wc -l | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$ELBV2_JSONL"; : > "$TG_JSONL"; : > "$CLASSIC_JSONL"
  cat "$TMP_ELBV2"  >> "$ELBV2_JSONL"
  cat "$TMP_TG"     >> "$TG_JSONL"
  cat "$TMP_CLASSIC">> "$CLASSIC_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   - $ELBV2_JSONL"
  echo "   - $TG_JSONL"
  echo "   - $CLASSIC_JSONL"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  # FIXED: add the missing space before $CLASSIC_CSV
  jsonl_to_csv "$TMP_ELBV2"  "$ELBV2_CSV"
  jsonl_to_csv "$TMP_TG"     "$TG_CSV"
  jsonl_to_csv "$TMP_CLASSIC" "$CLASSIC_CSV"
  echo "✅ Wrote CSV:"
  echo "   - $ELBV2_CSV"
  echo "   - $TG_CSV"
  echo "   - $CLASSIC_CSV"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " ELB Inventory (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Counts: elbv2=$COUNT_ELBV2, targetGroups=$COUNT_TG, classic=$COUNT_CLASSIC"
  echo "------------------------------------------------------------"

  echo "Per-region ELBv2 counts (by type):"
  if [[ -s "$TMP_ELBV2" ]]; then
    jq -r '[.Region, (.Type // "unknown")] | @tsv' < "$TMP_ELBV2" \
    | awk -F'\t' '{print $1"\t"$2}' \
    | sort | uniq -c \
    | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "ELBv2 Load Balancers:"
  print_objects_console "$TMP_ELBV2" "ELBv2"

  echo "Target Groups:"
  print_objects_console "$TMP_TG" "TargetGroup"

  echo "Classic ELBs:"
  print_objects_console "$TMP_CLASSIC" "ClassicELB"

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
