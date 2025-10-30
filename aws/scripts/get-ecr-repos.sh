#!/usr/bin/env bash
# get-ecr-repos.sh
# Lists Amazon ECR (private) repositories across regions, with optional enrichment.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-ecr-repos.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#       --jsonl FILE             JSONL output (default: ecr-repositories.jsonl)
#       --csv FILE               CSV output  (default: ecr-repositories.csv)
#       --regions "r1 r2"        Space-separated region override (default: discover via EC2)
#       --name-contains STR      Filter by repository name substring (case-insensitive)
#       --include-lifecycle      Enrich with lifecycle policy text (if present)
#       --include-tags           Enrich with tags (TagList)
#       --include-image-count    Enrich with ImageCount (number of images)
#       --only-nonempty          Keep repos with ImageCount > 0 (implies include-image-count)
#       --include-all            Enable all enrichers above
#   -h, --help                   Show help
#
# Examples:
#   ./get-ecr-repos.sh --profile admin-cli-sso
#   ./get-ecr-repos.sh -p admin-cli-sso -m csv --include-image-count
#   ./get-ecr-repos.sh -p admin-cli-sso -m all --regions "us-east-1 us-west-2" --include-all

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
JSONL_FILE="ecr-repositories.jsonl"
CSV_FILE="ecr-repositories.csv"
REGIONS_OVERRIDE=""
NAME_CONTAINS=""

INC_LC=0
INC_TAGS=0
INC_IMGCOUNT=0
ONLY_NONEMPTY=0

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-ecr-repos.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --regions "us-east-1 us-west-2"
  --name-contains platform
  --include-all
USAGE
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl (only objects), $2 = output csv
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
                  if . == null then ""
                  elif (type=="array" or type=="object") then (tojson)
                  else tostring
                  end )
            ] | @csv )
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
            | "    \(.key): " + ( .value
                | if type=="array" or type=="object" then (tojson) else tostring end )'
        echo
      done
  else
    echo "  (none)"
  fi
}

count_images_for_repo() {
  # $1 = region, $2 = repositoryName
  local r="$1" repo="$2" token=""
  local count=0 page
  while :; do
    if [[ -n "$token" ]]; then
      page="$(aws ecr list-images --repository-name "$repo" --max-items 1000 --starting-token "$token" --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    else
      page="$(aws ecr list-images --repository-name "$repo" --max-items 1000 --region "$r" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
    fi
    # Increment by items on this page
    count=$(( count + $(printf '%s' "$page" | jq '[.imageIds[]?] | length') ))
    token="$(printf '%s' "$page" | jq -r '.NextToken // empty')"
    [[ -n "$token" ]] || break
  done
  echo "$count"
}

# --------------------------- Arg parse --------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2 ;;
    --jsonl) JSONL_FILE="${2-}"; shift 2 ;;
    --csv)  CSV_FILE="${2-}"; shift 2 ;;
    --regions) REGIONS_OVERRIDE="${2-}"; shift 2 ;;
    --name-contains) NAME_CONTAINS="${2-}"; shift 2 ;;
    --include-lifecycle) INC_LC=1; shift ;;
    --include-tags) INC_TAGS=1; shift ;;
    --include-image-count) INC_IMGCOUNT=1; shift ;;
    --only-nonempty) ONLY_NONEMPTY=1; INC_IMGCOUNT=1; shift ;;
    --include-all) INC_LC=1; INC_TAGS=1; INC_IMGCOUNT=1; shift ;;
    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws
need_cmd jq

# --------------------------- Regions ----------------------------
if [[ -n "$REGIONS_OVERRIDE" ]]; then
  REGIONS="$REGIONS_OVERRIDE"
else
  echo "Fetching list of AWS regions (profile: $PROFILE)..."
  REGIONS="$(aws ec2 describe-regions --query 'Regions[].RegionName' --output text --profile "$PROFILE")"
fi
[[ -n "${REGIONS// }" ]] || die "No regions found."

# --------------------------- Collect ----------------------------
TMP_RAW="$(mktemp -t ecr-repos.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_RAW" "$TMP_CLEAN" "$TMP_FILT"' EXIT

echo "Scanning ECR repositories across regions..."
for r in $REGIONS; do
  echo "-> $r ECR repositories"
  # ECR is paginated; use --no-paginate (AWS CLI v2 paginates by default) or handle NextToken
  # We'll let CLI paginate; it merges pages automatically in --output json.
  aws ecr describe-repositories --region "$r" --profile "$PROFILE" --output json 2>/dev/null \
  | jq -c --arg region "$r" '.repositories[]? | . + {Region:$region}' >> "$TMP_RAW" || true
done

# --------------------------- Enrich (optional) ------------------
if [[ -s "$TMP_RAW" ]]; then
  # Lifecycle policy text
  if [[ $INC_LC -eq 1 ]]; then
    echo "Enriching with lifecycle policies..."
    while IFS= read -r line; do
      repo="$(jq -r '.repositoryName // empty' <<< "$line")"
      rgn="$(jq -r '.Region // empty' <<< "$line")"
      if [[ -n "$repo" && -n "$rgn" ]]; then
        lc="$(aws ecr get-lifecycle-policy --repository-name "$repo" --region "$rgn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        printf '%s\n' "$line" \
        | jq -c --argjson lp "$lc" '. + {LifecyclePolicyText: ($lp.lifecyclePolicyText // null)}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.lc" && mv "${TMP_RAW}.lc" "$TMP_RAW"
  fi

  # Tags
  if [[ $INC_TAGS -eq 1 ]]; then
    echo "Enriching with repository tags..."
    while IFS= read -r line; do
      arn="$(jq -r '.repositoryArn // empty' <<< "$line")"
      rgn="$(jq -r '.Region // empty' <<< "$line")"
      if [[ -n "$arn" && -n "$rgn" ]]; then
        tg="$(aws ecr list-tags-for-resource --resource-arn "$arn" --region "$rgn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        printf '%s\n' "$line" \
        | jq -c --argjson t "$tg" '. + {Tags: ($t.tags // [])}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.tg" && mv "${TMP_RAW}.tg" "$TMP_RAW"
  fi

  # Image count
  if [[ $INC_IMGCOUNT -eq 1 ]]; then
    echo "Counting images per repository..."
    while IFS= read -r line; do
      repo="$(jq -r '.repositoryName // empty' <<< "$line")"
      rgn="$(jq -r '.Region // empty' <<< "$line")"
      if [[ -n "$repo" && -n "$rgn" ]]; then
        cnt="$(count_images_for_repo "$rgn" "$repo")"
        printf '%s\n' "$line" | jq -c --argjson c "$cnt" '. + {ImageCount: $c}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_RAW") > "${TMP_RAW}.ic" && mv "${TMP_RAW}.ic" "$TMP_RAW"
  fi
fi

# --------------------------- Sanitize + filter ------------------
TMP_CLEAN="$(mktemp -t ecr-repos.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_RAW" > "$TMP_CLEAN" || true

TMP_FILT="$TMP_CLEAN"

# Name contains filter
if [[ -n "$NAME_CONTAINS" ]]; then
  jq --arg q "$NAME_CONTAINS" -c 'select( (.repositoryName // "") | test($q; "i") )' "$TMP_FILT" > "${TMP_FILT}.name" || true
  TMP_FILT="${TMP_FILT}.name"
fi

# Only non-empty (requires ImageCount)
if [[ $ONLY_NONEMPTY -eq 1 ]]; then
  jq -c 'select( ((.ImageCount // 0) | tonumber) > 0 )' "$TMP_FILT" > "${TMP_FILT}.nonempty" || true
  TMP_FILT="${TMP_FILT}.nonempty"
fi

COUNT_TOTAL=$(jq -c 'select(type=="object")' "$TMP_FILT" | wc -l | tr -d '[:space:]')

# --------------------------- Outputs ----------------------------
emit_jsonl() { : > "$JSONL_FILE"; cat "$TMP_FILT" >> "$JSONL_FILE"; echo "✅ Wrote JSONL: $JSONL_FILE"; }
emit_csv()   { jsonl_to_csv "$TMP_FILT" "$CSV_FILE"; echo "✅ Wrote CSV: $CSV_FILE"; }

pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " ECR Repositories (profile: $PROFILE)"
  echo " Regions: $REGIONS"
  echo " Count: ${COUNT_TOTAL:-0}"
  echo "------------------------------------------------------------"

  echo "Per-region counts (by tag mutability):"
  if [[ -s "$TMP_FILT" ]]; then
    jq -r '[.Region, (.imageTagMutability // "unknown")] | @tsv' < "$TMP_FILT" \
    | sort | uniq -c | awk '{printf "  - %s / %s: %s\n", $2, $3, $1}'
  else
    echo "  (none)"
  fi

  echo
  echo "Repositories:"
  print_objects_console "$TMP_FILT" "ECRRepository"

  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
