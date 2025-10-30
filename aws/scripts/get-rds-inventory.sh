#!/usr/bin/env bash
# get-rds-inventory.sh
# Lists RDS DB instances and snapshots across regions.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-rds-inventory.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#       --instances-jsonl FILE   JSONL for instances (default: rds-instances.jsonl)
#       --snapshots-jsonl FILE   JSONL for snapshots (default: rds-snapshots.jsonl)
#       --instances-csv   FILE   CSV for instances (default: rds-instances.csv)
#       --snapshots-csv   FILE   CSV for snapshots (default: rds-snapshots.csv)
#       --include-tags           Include tags for instances & snapshots (extra API calls)
#   -h, --help                   Show help
#
# Examples:
#   ./get-rds-inventory.sh --profile admin-cli-sso
#   ./get-rds-inventory.sh -p admin-cli-sso -m jsonl
#   ./get-rds-inventory.sh -p admin-cli-sso -m csv
#   ./get-rds-inventory.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --include-tags

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
REGIONS_OVERRIDE=""
INC_TAGS=0

INST_JSONL="rds-instances.jsonl"
SNAP_JSONL="rds-snapshots.jsonl"
INST_CSV="rds-instances.csv"
SNAP_CSV="rds-snapshots.csv"

# --------------------------- Helpers ----------------------------
die() { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-rds-inventory.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --include-tags
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl, $2 = output csv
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
    --instances-jsonl) INST_JSONL="${2-}"; shift 2 ;;
    --snapshots-jsonl) SNAP_JSONL="${2-}"; shift 2 ;;
    --instances-csv)  INST_CSV="${2-}"; shift 2 ;;
    --snapshots-csv)  SNAP_CSV="${2-}"; shift 2 ;;
    --include-tags) INC_TAGS=1; shift ;;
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
TMP_INST_RAW="$(mktemp -t rds-instances.raw.XXXXXX.jsonl)"
TMP_SNAP_RAW="$(mktemp -t rds-snapshots.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_INST_RAW" "$TMP_SNAP_RAW" "$TMP_INST" "$TMP_SNAP"' EXIT

# --------------------------- Collect ----------------------------
echo "Scanning RDS across regions..."
for r in $REGIONS; do
  echo "-> $r RDS instances"
  aws rds describe-db-instances --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.DBInstances[]? | . + {Region:$region}' >> "$TMP_INST_RAW" || true

  echo "-> $r RDS snapshots"
  aws rds describe-db-snapshots --region "$r" --profile "$PROFILE" --output json \
  | jq -c --arg region "$r" '.DBSnapshots[]? | . + {Region:$region}' >> "$TMP_SNAP_RAW" || true
done

# Optional: tags enrichment
if [[ $INC_TAGS -eq 1 ]]; then
  echo "Enriching with tags (instances & snapshots)..."
  # Instances: require DBInstanceArn
  if [[ -s "$TMP_INST_RAW" ]]; then
    while IFS= read -r line; do
      ARN="$(jq -r '.DBInstanceArn // empty' <<< "$line")"
      if [[ -n "$ARN" ]]; then
        T="$(aws rds list-tags-for-resource --resource-name "$ARN" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        echo "$line" | jq -c --argjson t "$T" '. + {Tags: ($t.TagList // [])}'
      else
        echo "$line"
      fi
    done < <(jq -c 'select(type=="object")' "$TMP_INST_RAW") > "${TMP_INST_RAW}.tags" || true
    mv "${TMP_INST_RAW}.tags" "$TMP_INST_RAW"
  fi

  # Snapshots: require DBSnapshotArn (present for most snapshot types)
  if [[ -s "$TMP_SNAP_RAW" ]]; then
    while IFS= read -r line; do
      ARN="$(jq -r '.DBSnapshotArn // empty' <<< "$line")"
      if [[ -n "$ARN" ]]; then
        T="$(aws rds list-tags-for-resource --resource-name "$ARN" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        echo "$line" | jq -c --argjson t "$T" '. + {Tags: ($t.TagList // [])}'
      else
        echo "$line"
      fi
    done < <(jq -c 'select(type=="object")' "$TMP_SNAP_RAW") > "${TMP_SNAP_RAW}.tags" || true
    mv "${TMP_SNAP_RAW}.tags" "$TMP_SNAP_RAW"
  fi
fi

# --------------------------- Sanitize ---------------------------
TMP_INST="$(mktemp -t rds-instances.clean.XXXXXX.jsonl)"
TMP_SNAP="$(mktemp -t rds-snapshots.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_INST_RAW" > "$TMP_INST" || true
jq -c 'select(type=="object")' "$TMP_SNAP_RAW" > "$TMP_SNAP" || true

COUNT_INST=$(jq -c 'select(type=="object")' "$TMP_INST" | wc -l | tr -d '[:space:]')
COUNT_SNAP=$(jq -c 'select(type=="object")' "$TMP_SNAP" | wc -l | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$INST_JSONL"; : > "$SNAP_JSONL"
  cat "$TMP_INST" >> "$INST_JSONL"
  cat "$TMP_SNAP" >> "$SNAP_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   - $INST_JSONL"
  echo "   - $SNAP_JSONL"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  jsonl_to_csv "$TMP_INST" "$INST_CSV"
  jsonl_to_csv "$TMP_SNAP" "$SNAP_CSV"
  echo "✅ Wrote CSV:"
  echo "   - $INST_CSV"
  echo "   - $SNAP_CSV"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " RDS Inventory (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Counts: instances=$COUNT_INST, snapshots=$COUNT_SNAP"
  echo "------------------------------------------------------------"

  echo "Per-region instance counts:"
  if [[ -s "$TMP_INST" ]]; then
    jq -r '.Region' < "$TMP_INST" | sort | uniq -c | awk '{printf "  - %s: %s\n", $2, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "DB Instances:"
  print_objects_console "$TMP_INST" "DBInstance"

  echo "DB Snapshots:"
  print_objects_console "$TMP_SNAP" "DBSnapshot"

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
