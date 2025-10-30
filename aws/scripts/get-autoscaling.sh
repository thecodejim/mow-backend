#!/usr/bin/env bash
# get-autoscaling.sh
# Lists Auto Scaling Groups, Launch Configurations, and EC2 Launch Templates across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-autoscaling.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#       --asg-name-contains STR  Filter ASGs where name contains STR (case-insensitive)
#       --include-lt-versions    Enrich Launch Templates with Versions (extra API calls)
#       --asg-jsonl FILE         JSONL for ASGs (default: autoscaling-groups.jsonl)
#       --lc-jsonl  FILE         JSONL for Launch Configs (default: launch-configs.jsonl)
#       --lt-jsonl  FILE         JSONL for Launch Templates (default: launch-templates.jsonl)
#       --asg-csv   FILE         CSV for ASGs (default: autoscaling-groups.csv)
#       --lc-csv    FILE         CSV for Launch Configs (default: launch-configs.csv)
#       --lt-csv    FILE         CSV for Launch Templates (default: launch-templates.csv)
#   -h, --help                   Show help
#
# Examples:
#   ./get-autoscaling.sh --profile admin-cli-sso
#   ./get-autoscaling.sh -p admin-cli-sso -m jsonl
#   ./get-autoscaling.sh -p admin-cli-sso -m csv
#   ./get-autoscaling.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --include-lt-versions
#
set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # env or --profile
REGIONS_OVERRIDE=""
ASG_NAME_CONTAINS=""
INC_LT_VERSIONS=0

ASG_JSONL="autoscaling-groups.jsonl"
LC_JSONL="launch-configs.jsonl"
LT_JSONL="launch-templates.jsonl"

ASG_CSV="autoscaling-groups.csv"
LC_CSV="launch-configs.csv"
LT_CSV="launch-templates.csv"

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-autoscaling.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --asg-name-contains web
  --include-lt-versions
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
  # $1 = input jsonl (only objects), $2 = label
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
    --asg-name-contains) ASG_NAME_CONTAINS="${2-}"; shift 2 ;;
    --include-lt-versions) INC_LT_VERSIONS=1; shift ;;
    --asg-jsonl) ASG_JSONL="${2-}"; shift 2 ;;
    --lc-jsonl)  LC_JSONL="${2-}"; shift 2 ;;
    --lt-jsonl)  LT_JSONL="${2-}"; shift 2 ;;
    --asg-csv)   ASG_CSV="${2-}"; shift 2 ;;
    --lc-csv)    LC_CSV="${2-}"; shift 2 ;;
    --lt-csv)    LT_CSV="${2-}"; shift 2 ;;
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
TMP_ASG_RAW="$(mktemp -t asg.raw.XXXXXX.jsonl)"
TMP_LC_RAW="$(mktemp -t lc.raw.XXXXXX.jsonl)"
TMP_LT_RAW="$(mktemp -t lt.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_ASG_RAW" "$TMP_LC_RAW" "$TMP_LT_RAW" "$TMP_ASG" "$TMP_LC" "$TMP_LT" "$TMP_ASG_F" "$TMP_LC_F" "$TMP_LT_F"' EXIT

# --------------------------- Collect ----------------------------
echo "Scanning Auto Scaling inventory across regions..."
for r in $REGIONS; do
  echo "-> $r ASGs"
  aws autoscaling describe-auto-scaling-groups --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.AutoScalingGroups[]? | . + {Region:$region}' >> "$TMP_ASG_RAW" || true

  echo "-> $r Launch Configs"
  aws autoscaling describe-launch-configurations --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.LaunchConfigurations[]? | . + {Region:$region}' >> "$TMP_LC_RAW" || true

  echo "-> $r Launch Templates"
  aws ec2 describe-launch-templates --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.LaunchTemplates[]? | . + {Region:$region}' >> "$TMP_LT_RAW" || true
done

# --------------------------- Optional enrichment ----------------
if [[ $INC_LT_VERSIONS -eq 1 && -s "$TMP_LT_RAW" ]]; then
  echo "Enriching Launch Templates with Versions..."
  while IFS= read -r line; do
    lt_id="$(jq -r '.LaunchTemplateId // empty' <<< "$line")"
    region="$(jq -r '.Region // empty' <<< "$line")"
    if [[ -n "$lt_id" && -n "$region" ]]; then
      vers="$(aws ec2 describe-launch-template-versions --launch-template-id "$lt_id" --region "$region" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" \
      | jq -c --argjson v "$vers" '. + {Versions: ($v.LaunchTemplateVersions // [])}'
    else
      printf '%s\n' "$line"
    fi
  done < <(jq -c 'select(type=="object")' "$TMP_LT_RAW") > "${TMP_LT_RAW}.vers" || true
  mv "${TMP_LT_RAW}.vers" "$TMP_LT_RAW"
fi

# --------------------------- Sanitize ---------------------------
TMP_ASG="$(mktemp -t asg.clean.XXXXXX.jsonl)"
TMP_LC="$(mktemp -t lc.clean.XXXXXX.jsonl)"
TMP_LT="$(mktemp -t lt.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_ASG_RAW" > "$TMP_ASG" || true
jq -c 'select(type=="object")' "$TMP_LC_RAW" > "$TMP_LC" || true
jq -c 'select(type=="object")' "$TMP_LT_RAW" > "$TMP_LT" || true

# --------------------------- Optional filtering -----------------
TMP_ASG_F="$TMP_ASG"
if [[ -n "$ASG_NAME_CONTAINS" ]]; then
  jq --arg q "$ASG_NAME_CONTAINS" -c '
    select( (.AutoScalingGroupName // "") | test($q; "i") )
  ' "$TMP_ASG" > "${TMP_ASG}.name" || true
  TMP_ASG_F="${TMP_ASG}.name"
fi

TMP_LC_F="$TMP_LC"
TMP_LT_F="$TMP_LT"

COUNT_ASG=$(jq -c 'select(type=="object")' "$TMP_ASG_F" | wc -l | tr -d '[:space:]')
COUNT_LC=$(jq -c 'select(type=="object")' "$TMP_LC_F" | wc -l | tr -d '[:space:]')
COUNT_LT=$(jq -c 'select(type=="object")' "$TMP_LT_F" | wc -l | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$ASG_JSONL"; : > "$LC_JSONL"; : > "$LT_JSONL"
  cat "$TMP_ASG_F" >> "$ASG_JSONL"
  cat "$TMP_LC_F" >> "$LC_JSONL"
  cat "$TMP_LT_F" >> "$LT_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   - $ASG_JSONL"
  echo "   - $LC_JSONL"
  echo "   - $LT_JSONL"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  jsonl_to_csv "$TMP_ASG_F" "$ASG_CSV"
  jsonl_to_csv "$TMP_LC_F" "$LC_CSV"
  jsonl_to_csv "$TMP_LT_F" "$LT_CSV"
  echo "✅ Wrote CSV:"
  echo "   - $ASG_CSV"
  echo "   - $LC_CSV"
  echo "   - $LT_CSV"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " Auto Scaling Inventory (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Counts: asgs=$COUNT_ASG, launchConfigs=$COUNT_LC, launchTemplates=$COUNT_LT"
  echo "------------------------------------------------------------"

  echo "Per-region ASG counts:"
  if [[ -s "$TMP_ASG_F" ]]; then
    jq -r '.Region' < "$TMP_ASG_F" | sort | uniq -c | awk '{printf "  - %s: %s\n", $2, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "Auto Scaling Groups:"
  print_objects_console "$TMP_ASG_F" "ASG"

  echo "Launch Configurations:"
  print_objects_console "$TMP_LC_F" "LaunchConfig"

  echo "Launch Templates:"
  print_objects_console "$TMP_LT_F" "LaunchTemplate"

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
