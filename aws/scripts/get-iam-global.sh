#!/usr/bin/env bash
# get-iam-global.sh
# Lists IAM SAML providers and Virtual MFA devices (global service).
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-iam-global.sh [options]
#
# Options:
#   -p, --profile PROFILE         AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE               console | jsonl | csv | all   (default: console)
#       --saml-jsonl  FILE        JSONL for SAML providers (default: iam-saml-providers.jsonl)
#       --mfa-jsonl   FILE        JSONL for Virtual MFA (default: iam-virtual-mfa-devices.jsonl)
#       --saml-csv    FILE        CSV for SAML providers (default: iam-saml-providers.csv)
#       --mfa-csv     FILE        CSV for Virtual MFA (default: iam-virtual-mfa-devices.csv)
#       --include-saml-metadata   Enrich SAML providers with get-saml-provider (ValidUntil, SAMLMetadataDocument)
#       --mfa assigned|unassigned Include only assigned or only unassigned virtual MFA devices
#       --saml-contains STR       Filter SAML provider ARN substring (case-insensitive)
#   -h, --help                    Show help
#
# Examples:
#   ./get-iam-global.sh --profile admin-cli-sso
#   ./get-iam-global.sh -p admin-cli-sso -m csv
#   ./get-iam-global.sh -p admin-cli-sso -m all --include-saml-metadata
#   ./get-iam-global.sh -p admin-cli-sso --mfa unassigned

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"
SAML_JSONL="iam-saml-providers.jsonl"
MFA_JSONL="iam-virtual-mfa-devices.jsonl"
SAML_CSV="iam-saml-providers.csv"
MFA_CSV="iam-virtual-mfa-devices.csv"
INC_SAML_META=0
MFA_FILTER=""          # assigned|unassigned|""
SAML_CONTAINS=""

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  cat <<'USAGE'
Usage:
  get-iam-global.sh [options]

Try:
  --profile admin-cli-sso
  --mode console|jsonl|csv|all
  --include-saml-metadata
  --mfa assigned   (only devices attached to a user)
  --mfa unassigned (only devices not yet attached)
  --saml-contains "corp"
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
            | "    \(.key): " + ( .value
                | if type=="array" or type=="object" then (tojson) else tostring end )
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
    --saml-jsonl) SAML_JSONL="${2-}"; shift 2 ;;
    --mfa-jsonl)  MFA_JSONL="${2-}"; shift 2 ;;
    --saml-csv)   SAML_CSV="${2-}"; shift 2 ;;
    --mfa-csv)    MFA_CSV="${2-}"; shift 2 ;;
    --include-saml-metadata) INC_SAML_META=1; shift ;;
    --mfa) MFA_FILTER="${2-}"; shift 2 ;;
    --saml-contains) SAML_CONTAINS="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws
need_cmd jq

# --------------------------- Temp files -------------------------
TMP_SAML_RAW="$(mktemp -t iam-saml.raw.XXXXXX.jsonl)"
TMP_MFA_RAW="$(mktemp -t iam-mfa.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_SAML_RAW" "$TMP_MFA_RAW" "$TMP_SAML" "$TMP_MFA" "$TMP_SAML_F" "$TMP_MFA_F"' EXIT

# --------------------------- Collect SAML providers -------------
echo "→ IAM SAML providers"
aws iam list-saml-providers --profile "$PROFILE" --output json \
| jq -c '.SAMLProviderList[]? | .' >> "$TMP_SAML_RAW" || true

# Optional enrichment: get-saml-provider (adds ValidUntil + raw SAMLMetadataDocument)
if [[ $INC_SAML_META -eq 1 && -s "$TMP_SAML_RAW" ]]; then
  echo "  Enriching SAML providers with get-saml-provider..."
  while IFS= read -r line; do
    arn="$(jq -r '.Arn // empty' <<< "$line")"
    if [[ -n "$arn" ]]; then
      meta="$(aws iam get-saml-provider --saml-provider-arn "$arn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" \
      | jq -c --argjson m "$meta" '. + {ValidUntil: ($m.ValidUntil // null), SAMLMetadataDocument: ($m.SAMLMetadataDocument // null)}'
    else
      printf '%s\n' "$line"
    fi
  done < <(jq -c 'select(type=="object")' "$TMP_SAML_RAW") > "${TMP_SAML_RAW}.meta" || true
  mv "${TMP_SAML_RAW}.meta" "$TMP_SAML_RAW"
fi

# --------------------------- Collect Virtual MFA ----------------
echo "→ IAM virtual MFA devices"
aws iam list-virtual-mfa-devices --profile "$PROFILE" --output json \
| jq -c '.VirtualMFADevices[]? | .' >> "$TMP_MFA_RAW" || true

# --------------------------- Sanitize ---------------------------
TMP_SAML="$(mktemp -t iam-saml.clean.XXXXXX.jsonl)"
TMP_MFA="$(mktemp -t iam-mfa.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_SAML_RAW" > "$TMP_SAML" || true
jq -c 'select(type=="object")' "$TMP_MFA_RAW"  > "$TMP_MFA"  || true

# --------------------------- Optional filtering -----------------
TMP_SAML_F="$TMP_SAML"
TMP_MFA_F="$TMP_MFA"

# Filter SAML provider ARN substring (case-insensitive)
if [[ -n "$SAML_CONTAINS" ]]; then
  jq --arg q "$SAML_CONTAINS" -c 'select( (.Arn // "") | test($q; "i") )' "$TMP_SAML" > "${TMP_SAML}.flt" || true
  TMP_SAML_F="${TMP_SAML}.flt"
fi

# Filter MFA devices: assigned vs unassigned
if [[ -n "$MFA_FILTER" ]]; then
  case "$(echo "$MFA_FILTER" | awk '{print tolower($0)}')" in
    assigned)
      jq -c 'select(.User != null)' "$TMP_MFA" > "${TMP_MFA}.flt" || true
      TMP_MFA_F="${TMP_MFA}.flt"
      ;;
    unassigned)
      jq -c 'select(.User == null)' "$TMP_MFA" > "${TMP_MFA}.flt" || true
      TMP_MFA_F="${TMP_MFA}.flt"
      ;;
    *)
      die "Invalid --mfa value '$MFA_FILTER' (use assigned|unassigned)"
      ;;
  esac
fi

COUNT_SAML=$(jq -c 'select(type=="object")' "$TMP_SAML_F" | wc -l | tr -d '[:space:]')
COUNT_MFA=$(jq -c 'select(type=="object")' "$TMP_MFA_F" | wc -l | tr -d '[:space:]')

# --------------------------- Emit JSONL -------------------------
emit_jsonl() {
  : > "$SAML_JSONL"; : > "$MFA_JSONL"
  cat "$TMP_SAML_F" >> "$SAML_JSONL"
  cat "$TMP_MFA_F"  >> "$MFA_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   • $SAML_JSONL"
  echo "   • $MFA_JSONL"
}

# --------------------------- Emit CSV ---------------------------
emit_csv() {
  jsonl_to_csv "$TMP_SAML_F" "$SAML_CSV"
  jsonl_to_csv "$TMP_MFA_F"  "$MFA_CSV"
  echo "✅ Wrote CSV:"
  echo "   • $SAML_CSV"
  echo "   • $MFA_CSV"
}

# --------------------------- Console ----------------------------
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " IAM (global) — SAML Providers & Virtual MFA Devices (profile: $PROFILE)"
  echo " Counts: samlProviders=$COUNT_SAML, virtualMfaDevices=$COUNT_MFA"
  echo "------------------------------------------------------------"

  echo "SAML Providers:"
  print_objects_console "$TMP_SAML_F" "SAMLProvider"

  echo "Virtual MFA Devices:"
  print_objects_console "$TMP_MFA_F" "VirtualMFA"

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
