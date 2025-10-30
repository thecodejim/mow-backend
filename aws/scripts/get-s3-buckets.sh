#!/usr/bin/env bash
# get-s3-buckets.sh
# Lists all S3 buckets (global), resolves each bucket's region, and can optionally enrich with more metadata.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-s3-buckets.sh [options]
#
# Options:
#   -p, --profile PROFILE       AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE             console | jsonl | csv | all   (default: console)
#       --jsonl FILE            JSONL output (default: s3-buckets.jsonl)
#       --csv FILE              CSV output  (default: s3-buckets.csv)
#       --include-tags          Include bucket tags (Tagging)
#       --include-versioning    Include bucket versioning status
#       --include-encryption    Include default encryption config
#       --include-pab           Include Public Access Block config
#       --include-acl           Include bucket ACL (can be large)
#       --include-all           Include all the above
#   -h, --help                  Show help
#
# Examples:
#   ./get-s3-buckets.sh --profile admin-cli-sso
#   ./get-s3-buckets.sh -p admin-cli-sso -m jsonl
#   ./get-s3-buckets.sh -p admin-cli-sso -m csv --include-versioning
#   ./get-s3-buckets.sh -p admin-cli-sso -m all --include-all

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
JSONL_FILE="s3-buckets.jsonl"
CSV_FILE="s3-buckets.csv"

INC_TAGS=0
INC_VERS=0
INC_ENC=0
INC_PAB=0
INC_ACL=0

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-s3-buckets.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --include-tags --include-versioning --include-encryption --include-pab --include-acl
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl (must contain only JSON objects), $2 = output csv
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
  # $1 = input jsonl (only JSON objects), $2 = label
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
    --jsonl) JSONL_FILE="${2-}"; shift 2 ;;
    --csv)  CSV_FILE="${2-}"; shift 2 ;;

    --include-tags)       INC_TAGS=1; shift ;;
    --include-versioning) INC_VERS=1; shift ;;
    --include-encryption) INC_ENC=1;  shift ;;
    --include-pab)        INC_PAB=1;  shift ;;
    --include-acl)        INC_ACL=1;  shift ;;
    --include-all)        INC_TAGS=1; INC_VERS=1; INC_ENC=1; INC_PAB=1; INC_ACL=1; shift ;;

    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws
need_cmd jq

# --------------------------- Collect ---------------------------
TMP_JSONL_RAW="$(mktemp -t s3-buckets.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_JSONL_RAW" "$TMP_JSONL"' EXIT

echo "→ Listing buckets (global)..."
LIST_JSON="$(aws s3api list-buckets --profile "$PROFILE" --output json || echo '{"Buckets":[],"Owner":{}}')"

OWNER_JSON="$(printf '%s\n' "$LIST_JSON" | jq -c '.Owner // {}')"

printf '%s\n' "$LIST_JSON" | jq -c '.Buckets[]?' | while read -r b; do
  NAME="$(printf '%s\n' "$b" | jq -r '.Name')"
  CREATED="$(printf '%s\n' "$b" | jq -r '.CreationDate')"

  # get-bucket-location returns null or "EU" for legacy (=> eu-west-1)
  LOC_JSON="$(aws s3api get-bucket-location --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
  LOC="$(printf '%s\n' "$LOC_JSON" | jq -r '.LocationConstraint // empty')"
  REGION="${LOC:-us-east-1}"
  if [[ "$REGION" == "EU" ]]; then REGION="eu-west-1"; fi

  # Base object
  OBJ="$(jq -n \
    --arg name "$NAME" \
    --arg created "$CREATED" \
    --arg region "$REGION" \
    --arg arn "arn:aws:s3:::$NAME" \
    --argjson owner "$OWNER_JSON" '
      {
        Name: $name,
        CreationDate: $created,
        Region: $region,
        Arn: $arn,
        Owner: $owner
      }')"

  # Optional enrichers (each tolerant of AccessDenied/missing config)
  if [[ $INC_TAGS -eq 1 ]]; then
    TAGS_JSON="$(aws s3api get-bucket-tagging --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    OBJ="$(jq -c --argjson t "$TAGS_JSON" '. + {Tags: ($t.TagSet // [])}' <<< "$OBJ")"
  fi

  if [[ $INC_VERS -eq 1 ]]; then
    VERS_JSON="$(aws s3api get-bucket-versioning --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    OBJ="$(jq -c --argjson v "$VERS_JSON" '. + {Versioning: $v}' <<< "$OBJ")"
  fi

  if [[ $INC_ENC -eq 1 ]]; then
    ENC_JSON="$(aws s3api get-bucket-encryption --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    OBJ="$(jq -c --argjson e "$ENC_JSON" '. + {Encryption: ($e.ServerSideEncryptionConfiguration // null)}' <<< "$OBJ")"
  fi

  if [[ $INC_PAB -eq 1 ]]; then
    PAB_JSON="$(aws s3api get-public-access-block --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    OBJ="$(jq -c --argjson p "$PAB_JSON" '. + {PublicAccessBlock: ($p.PublicAccessBlockConfiguration // null)}' <<< "$OBJ")"
  fi

  if [[ $INC_ACL -eq 1 ]]; then
    ACL_JSON="$(aws s3api get-bucket-acl --bucket "$NAME" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    OBJ="$(jq -c --argjson a "$ACL_JSON" '. + {Acl: $a}' <<< "$OBJ")"
  fi

  printf '%s\n' "$OBJ" >> "$TMP_JSONL_RAW"
  echo "  - $NAME ($REGION)"
done

# --------------------------- Sanitize & Count -------------------
# Keep only valid JSON objects to avoid mismatched counts or parse errors.
TMP_JSONL="$(mktemp -t s3-buckets.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_JSONL_RAW" > "$TMP_JSONL" || true

TOTAL_LINES=$(jq -c 'select(type=="object")' "$TMP_JSONL" | wc -l | tr -d '[:space:]')
echo "Total buckets found: ${TOTAL_LINES:-0}"

# --------------------------- Output: JSONL ----------------------
emit_jsonl() {
  : > "$JSONL_FILE"
  cat "$TMP_JSONL" >> "$JSONL_FILE"
  echo "✅ Wrote JSONL: $JSONL_FILE"
}

# --------------------------- Output: CSV ------------------------
emit_csv() {
  jsonl_to_csv "$TMP_JSONL" "$CSV_FILE"
  echo "✅ Wrote CSV: $CSV_FILE"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " S3 Buckets (profile: $PROFILE)"
  echo " Count: ${TOTAL_LINES:-0}"
  echo "------------------------------------------------------------"

  echo "Per-region counts:"
  if [[ -s "$TMP_JSONL" ]]; then
    jq -r '.Region // "unknown"' < "$TMP_JSONL" \
    | sort | uniq -c \
    | awk '{printf "  - %s: %s\n", $2, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "Buckets:"
  print_objects_console "$TMP_JSONL" "Bucket"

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
