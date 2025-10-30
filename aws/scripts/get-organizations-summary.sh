#!/usr/bin/env bash
# get-organizations-summary.sh
# Summarizes AWS Organizations roots and accounts (management + any members).
# Deps: bash, aws-cli, jq
#
# Examples:
#   # Pretty console output (default)
#   ./get-organizations-summary.sh --profile admin-cli-sso
#
#   # Write JSONL files
#   ./get-organizations-summary.sh -p admin-cli-sso -m jsonl
#
#   # Write CSV files
#   ./get-organizations-summary.sh -p admin-cli-sso -m csv
#
#   # Do everything
#   ./get-organizations-summary.sh -p admin-cli-sso -m all

set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"       # console | jsonl | csv | all
PROFILE="${AWS_PROFILE:-}"  # can be set via env or --profile
ROOTS_JSONL="org-roots.jsonl"
ACCTS_JSONL="org-accounts.jsonl"
ROOTS_CSV="org-roots.csv"
ACCTS_CSV="org-accounts.csv"

# --------------------------- Helpers ----------------------------
usage() {
  cat <<'USAGE'
Usage:
  get-organizations-summary.sh [options]

Options:
  -p, --profile PROFILE   AWS CLI profile to use (falls back to $AWS_PROFILE if set)
  -m, --mode MODE         Output mode: console | jsonl | csv | all  (default: console)
      --roots-jsonl FILE  JSONL file for roots (default: org-roots.jsonl)
      --accts-jsonl FILE  JSONL file for accounts (default: org-accounts.jsonl)
      --roots-csv FILE    CSV file for roots (default: org-roots.csv)
      --accts-csv FILE    CSV file for accounts (default: org-accounts.csv)
  -h, --help              Show this help and exit

Examples:
  ./get-organizations-summary.sh --profile admin-cli-sso
  ./get-organizations-summary.sh -p admin-cli-sso -m jsonl
  ./get-organizations-summary.sh -p admin-cli-sso -m csv
  ./get-organizations-summary.sh -p admin-cli-sso -m all
USAGE
}

die() { echo "Error: $*" >&2; exit 1; }

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }

# --------------------------- Arg parse --------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--profile) PROFILE="${2-}"; shift 2 ;;
    -m|--mode) OUTPUT_MODE="${2-}"; shift 2 ;;
    --roots-jsonl) ROOTS_JSONL="${2-}"; shift 2 ;;
    --accts-jsonl) ACCTS_JSONL="${2-}"; shift 2 ;;
    --roots-csv) ROOTS_CSV="${2-}"; shift 2 ;;
    --accts-csv) ACCTS_CSV="${2-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."

# --------------------------- Checks ----------------------------
need_cmd aws
need_cmd jq

# --------------------------- Fetch once ------------------------
echo "→ Fetching Organization roots (profile: $PROFILE)"
ROOTS_JSON="$(aws organizations list-roots --profile "$PROFILE" --output json || echo '{"Roots": []}')"

echo "→ Fetching Organization accounts (profile: $PROFILE)"
ACCTS_JSON="$(aws organizations list-accounts --profile "$PROFILE" --output json || echo '{"Accounts": []}')"

# --------------------------- Output: JSONL ----------------------
emit_jsonl() {
  : > "$ROOTS_JSONL"
  : > "$ACCTS_JSONL"
  jq -c '.Roots[]' <<< "$ROOTS_JSON" >> "$ROOTS_JSONL" || true
  jq -c '.Accounts[]' <<< "$ACCTS_JSON" >> "$ACCTS_JSONL" || true

  echo "✅ Wrote JSONL:"
  echo "   • $ROOTS_JSONL"
  echo "   • $ACCTS_JSONL"
}

# --------------------------- Output: CSV (dynamic, all fields) --
# Collects the union of keys across rows, then renders each row with all columns.
# For arrays/objects, value is compact JSON. Nulls become empty cells.
emit_csv() {
  # Roots CSV
  jq -r '
    .Roots as $rows
    | ($rows | map(keys_unsorted) | add | unique) as $cols
    | ($cols | join(",")),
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
  ' <<< "$ROOTS_JSON" > "$ROOTS_CSV"

  # Accounts CSV
  jq -r '
    .Accounts as $rows
    | ($rows | map(keys_unsorted) | add | unique) as $cols
    | ($cols | join(",")),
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
  ' <<< "$ACCTS_JSON" > "$ACCTS_CSV"

  echo "✅ Wrote CSV:"
  echo "   • $ROOTS_CSV"
  echo "   • $ACCTS_CSV"
}

# --------------------------- Output: Console (all fields) -------
# Prints every key/value found, including new/unknown ones (e.g., Arn, State).
# Complex values are shown as compact JSON.
pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " AWS Organizations Summary (profile: $PROFILE)"
  echo "------------------------------------------------------------"

  # Roots section
  ROOT_COUNT="$(jq '.Roots | length' <<< "$ROOTS_JSON")"
  echo
  echo "Roots: $ROOT_COUNT"
  jq -c '.Roots[]?' <<< "$ROOTS_JSON" \
  | while IFS= read -r obj; do
      echo "  - Root:"
      printf "%s\n" "$obj" \
      | jq -r 'to_entries
               | sort_by(.key)
               | .[]
               | "    \(.key): " + ( .value | if type=="array" or type=="object" then (tojson) else tostring end )'
      echo
    done

  # Accounts section
  ACCT_COUNT="$(jq '.Accounts | length' <<< "$ACCTS_JSON")"
  echo "Accounts: $ACCT_COUNT"
  jq -c '.Accounts[]?' <<< "$ACCTS_JSON" \
  | while IFS= read -r obj; do
      echo "  - Account:"
      printf "%s\n" "$obj" \
      | jq -r 'to_entries
               | sort_by(.key)
               | .[]
               | "    \(.key): " + ( .value | if type=="array" or type=="object" then (tojson) else tostring end )'
      echo
    done

  echo "Tip: use '-m jsonl' for raw JSONL or '-m csv' for spreadsheets."
}

# --------------------------- Dispatch --------------------------
case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
