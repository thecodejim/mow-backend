#!/usr/bin/env bash
# get-all-security-groups.sh
# Lists all Security Groups across regions, with optional enrichment of per-rule details.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-all-security-groups.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --jsonl FILE             JSONL output (default: security-groups.jsonl)
#       --csv FILE               CSV output  (default: security-groups.csv)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#   # Filters (all optional; default is no filtering):
#       --name-contains STR      Match GroupName substring (case-insensitive)
#       --tag-contains STR       Match any tag value substring (case-insensitive)
#       --vpc-id STR             Match VPC ID substring (e.g., vpc-abc123) (case-insensitive)
#       --only-default           Keep only the default security groups
#       --no-default             Exclude default security groups
#   # Enrichment (optional):
#       --include-rules          Join in describe-security-group-rules for each SG as SecurityGroupRules[]
#   -h, --help                   Show help
#
# Examples:
#   ./get-all-security-groups.sh --profile admin-cli-sso
#   ./get-all-security-groups.sh -p admin-cli-sso -m csv --no-default
#   ./get-all-security-groups.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --include-rules
#   ./get-all-security-groups.sh -p admin-cli-sso --name-contains web --tag-contains prod
#
set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="security-groups.jsonl"
CSV_FILE="security-groups.csv"
REGIONS_OVERRIDE=""

NAME_FILTER=""
TAG_FILTER=""
VPC_FILTER=""
ONLY_DEFAULT=0
NO_DEFAULT=0
INC_RULES=0

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage(){ cat <<'USAGE'
Usage:
  get-all-security-groups.sh [options]

Notes:
- --only-default and --no-default are mutually exclusive.
- --include-rules adds SecurityGroupRules[] (one object per rule, via describe-security-group-rules).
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

    --name-contains) NAME_FILTER="${2-}"; shift 2 ;;
    --tag-contains)  TAG_FILTER="${2-}"; shift 2 ;;
    --vpc-id)        VPC_FILTER="${2-}"; shift 2 ;;
    --only-default)  ONLY_DEFAULT=1; shift ;;
    --no-default)    NO_DEFAULT=1; shift ;;
    --include-rules) INC_RULES=1; shift ;;

    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

if [[ $ONLY_DEFAULT -eq 1 && $NO_DEFAULT -eq 1 ]]; then
  die "Choose only one: --only-default OR --no-default"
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
TMP_RAW="$(mktemp -t sgs.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILT"' EXIT

echo "Scanning Security Groups across regions..."
for r in $REGIONS; do
  echo "→ $r security groups"
  aws ec2 describe-security-groups \
    --region "$r" \
    --profile "$PROFILE" \
    --output json \
  | jq -c --arg region "$r" '.SecurityGroups[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Optional enrichment ----------------
if [[ $INC_RULES -eq 1 && -s "$TMP_RAW" ]]; then
  echo "Enriching with SecurityGroupRules (fine-grained rule objects)..."
  # Group per region to minimize API calls
  for r in $REGIONS; do
    # collect SG IDs for region r
    ids=( $(jq -r --arg r "$r" 'select(.Region==$r) | .GroupId' "$TMP_RAW") )
    [[ ${#ids[@]} -eq 0 ]] && continue
    # fetch all rules in region r; filter to our SGs
    rules_json="$(aws ec2 describe-security-group-rules --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    # Attach back to each SG line in region r
    while IFS= read -r line; do
      gid="$(jq -r '.GroupId' <<< "$line")"
      printf '%s\n' "$line" \
      | jq -c --arg gid "$gid" --argjson rules "$rules_json" '
          . + {SecurityGroupRules: ($rules.SecurityGroupRules // [] | map(select(.GroupId == $gid)))}
        '
    done < <(jq -c --arg r "$r" 'select(.Region==$r)' "$TMP_RAW")
  done > "${TMP_RAW}.enriched" || true
  mv "${TMP_RAW}.enriched" "$TMP_RAW"
fi

# --------------------------- Sanitize & Filter ------------------
TMP_CLEAN="$(mktemp -t sgs.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true
TMP_FILT="$TMP_CLEAN"

if [[ -n "$NAME_FILTER" ]]; then
  jq --arg q "$NAME_FILTER" -c 'select( (.GroupName // "") | test($q; "i") )' "$TMP_FILT" > "${TMP_FILT}.name" || true
  TMP_FILT="${TMP_FILT}.name"
fi

if [[ -n "$TAG_FILTER" ]]; then
  jq --arg q "$TAG_FILTER" -c '
    select( [ .Tags[]?.Value | strings | test($q; "i") ] | any )
  ' "$TMP_FILT" > "${TMP_FILT}.tag" || true
  TMP_FILT="${TMP_FILT}.tag"
fi

if [[ -n "$VPC_FILTER" ]]; then
  jq --arg q "$VPC_FILTER" -c 'select( (.VpcId // "") | test($q; "i") )' "$TMP_FILT" > "${TMP_FILT}.vpc" || true
  TMP_FILT="${TMP_FILT}.vpc"
fi

if [[ $ONLY_DEFAULT -eq 1 ]]; then
  jq -c 'select( (.GroupName // "") == "default" )' "$TMP_FILT" > "${TMP_FILT}.defonly" || true
  TMP_FILT="${TMP_FILT}.defonly"
fi

if [[ $NO_DEFAULT -eq 1 ]]; then
  jq -c 'select( (.GroupName // "") != "default" )' "$TMP_FILT" > "${TMP_FILT}.nodef" || true
  TMP_FILT="${TMP_FILT}.nodef"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILT" | wc -l | tr -d '[:space:]')

# --------------------------- Outputs ----------------------------
emit_jsonl(){ : > "$JSONL_FILE"; cat "$TMP_FILT" >> "$JSONL_FILE"; echo "✅ Wrote JSONL: $JSONL_FILE"; }
emit_csv(){ jsonl_to_csv "$TMP_FILT" "$CSV_FILE"; echo "✅ Wrote CSV: $CSV_FILE"; }

pretty_console(){
  echo
  echo "------------------------------------------------------------"
  echo " Security Groups (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"
  echo "Per-region counts (default vs non-default):"
  if [[ -s "$TMP_FILT" ]]; then
    jq -r '[.Region, (if (.GroupName // "")=="default" then "default" else "non-default" end)] | @tsv' < "$TMP_FILT" \
    | sort | uniq -c | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi
  echo
  echo "Security Groups:"
  print_objects_console "$TMP_FILT" "SecurityGroup"
  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
