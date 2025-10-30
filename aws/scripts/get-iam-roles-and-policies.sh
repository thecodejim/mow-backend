#!/usr/bin/env bash
# get-iam-roles-and-policies.sh
# Lists IAM Roles and IAM Policies (global; no region loop). Optional enrichment joins.
# Deps: bash, aws-cli, jq
#
# Usage:
#   ./get-iam-roles-and-policies.sh [options]
#
# Options:
#   -p, --profile PROFILE        AWS CLI profile (or set $AWS_PROFILE)
#   -m, --mode MODE              console | jsonl | csv | all   (default: console)
#
#   --roles-jsonl FILE           JSONL for roles    (default: iam-roles.jsonl)
#   --pols-jsonl  FILE           JSONL for policies (default: iam-policies.jsonl)
#   --roles-csv   FILE           CSV  for roles     (default: iam-roles.csv)
#   --pols-csv    FILE           CSV  for policies  (default: iam-policies.csv)
#
#   # Role filters (optional)
#   --role-name-contains STR     Keep roles whose name contains STR (case-insensitive)
#   --role-tag-contains  STR     Keep roles with any tag value containing STR (case-insensitive)
#
#   # Policy filters (optional)
#   --policy-scope SCOPE         local | aws | all  (default: local)
#   --policy-name-contains STR   Keep policies whose name contains STR (case-insensitive)
#
#   # Enrichment (optional; extra API calls)
#   --include-trust              Add up-to-date AssumeRolePolicyDocument (via get-role)
#   --include-last-used          Add RoleLastUsed from get-role
#   --include-attached           Add AttachedPolicies[] for each role
#   --include-inline             Add InlinePolicyNames[] for each role
#   --include-inline-docs        Add InlinePolicies[] (name + PolicyDocument) for each role
#   --include-instance-profiles  Add InstanceProfiles[] for each role
#   --include-policy-docs        For each policy: add DefaultVersionDocument (get-policy + get-policy-version)
#   --include-all                Enable all enrichment options above
#
# Examples:
#   ./get-iam-roles-and-policies.sh --profile admin-cli-sso
#   ./get-iam-roles-and-policies.sh -p admin-cli-sso -m csv
#   ./get-iam-roles-and-policies.sh -p admin-cli-sso -m all --include-all
#   ./get-iam-roles-and-policies.sh -p admin-cli-sso --policy-scope all --policy-name-contains S3
#
set -euo pipefail

# --------------------------- Defaults ---------------------------
OUTPUT_MODE="console"
PROFILE="${AWS_PROFILE:-}"

ROLES_JSONL="iam-roles.jsonl"
POLS_JSONL="iam-policies.jsonl"
ROLES_CSV="iam-roles.csv"
POLS_CSV="iam-policies.csv"

ROLE_NAME_CONTAINS=""
ROLE_TAG_CONTAINS=""
POLICY_SCOPE="local"      # local | aws | all
POLICY_NAME_CONTAINS=""

INC_TRUST=0
INC_LASTUSED=0
INC_ATTACHED=0
INC_INLINE=0
INC_INLINE_DOCS=0
INC_INST_PROFILES=0
INC_POLICY_DOCS=0

# --include-all convenience
INC_ALL=0

# --------------------------- Helpers ----------------------------
die()      { echo "Error: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Missing dependency: $1"; }
usage() {
  sed -n '1,120p' "$0" >/dev/null 2>&1 || true
  exit 0
}

jsonl_to_csv() {
  # $1 = input jsonl, $2 = output csv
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
                  else tostring end )
            ] | @csv )
      end
  ' < "$1" > "$2"
}

print_objects_console() {
  # $1 = input jsonl (objects), $2 = label
  local infile="$1" label="$2"
  if [[ -s "$infile" ]]; then
    jq -c 'select(type=="object")' "$infile" \
    | while IFS= read -r line; do
        echo "  - $label:"
        printf "%s\n" "$line" \
        | jq -r '
            to_entries | sort_by(.key) | .[]
            | "    \(.key): " + ( .value
                | if type=="array" or type=="object" then (tojson) else tostring end )'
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

    --roles-jsonl) ROLES_JSONL="${2-}"; shift 2 ;;
    --pols-jsonl)  POLS_JSONL="${2-}"; shift 2 ;;
    --roles-csv)   ROLES_CSV="${2-}"; shift 2 ;;
    --pols-csv)    POLS_CSV="${2-}"; shift 2 ;;

    --role-name-contains) ROLE_NAME_CONTAINS="${2-}"; shift 2 ;;
    --role-tag-contains)  ROLE_TAG_CONTAINS="${2-}"; shift 2 ;;
    --policy-scope) POLICY_SCOPE="$(echo "${2-}" | awk '{print tolower($0)}')"; shift 2 ;;
    --policy-name-contains) POLICY_NAME_CONTAINS="${2-}"; shift 2 ;;

    --include-trust)             INC_TRUST=1; shift ;;
    --include-last-used)         INC_LASTUSED=1; shift ;;
    --include-attached)          INC_ATTACHED=1; shift ;;
    --include-inline)            INC_INLINE=1; shift ;;
    --include-inline-docs)       INC_INLINE=1; INC_INLINE_DOCS=1; shift ;;
    --include-instance-profiles) INC_INST_PROFILES=1; shift ;;
    --include-policy-docs)       INC_POLICY_DOCS=1; shift ;;
    --include-all) INC_ALL=1; shift ;;

    -h|--help) usage ;;
    *) die "Unknown argument: $1 (use --help)";;
  esac
done

if [[ $INC_ALL -eq 1 ]]; then
  INC_TRUST=1; INC_LASTUSED=1; INC_ATTACHED=1; INC_INLINE=1; INC_INLINE_DOCS=1; INC_INST_PROFILES=1; INC_POLICY_DOCS=1
fi

case "$POLICY_SCOPE" in local|aws|all) ;; *) die "Invalid --policy-scope '$POLICY_SCOPE' (use local|aws|all)";; esac

[[ -n "$PROFILE" ]] || die "No profile set. Use --profile or set AWS_PROFILE."
need_cmd aws
need_cmd jq

# --------------------------- Temp files -------------------------
TMP_ROLES_RAW="$(mktemp -t iam-roles.raw.XXXXXX.jsonl)"
TMP_POLS_RAW="$(mktemp -t iam-pols.raw.XXXXXX.jsonl)"
trap 'rm -f "$TMP_ROLES_RAW" "$TMP_POLS_RAW" "$TMP_ROLES" "$TMP_POLS" "$TMP_ROLES_F" "$TMP_POLS_F"' EXIT

# --------------------------- Collect Roles ----------------------
echo "→ Listing IAM Roles"
aws iam list-roles --profile "$PROFILE" --output json \
| jq -c '.Roles[]? | .' >> "$TMP_ROLES_RAW" || true

# Optional role enrichment
if [[ -s "$TMP_ROLES_RAW" ]]; then
  # get-role for trust & last used
  if [[ $INC_TRUST -eq 1 || $INC_LASTUSED -eq 1 ]]; then
    echo "  Enriching roles with get-role (trust and/or last-used)..."
    while IFS= read -r line; do
      rn="$(jq -r '.RoleName // empty' <<< "$line")"
      if [[ -n "$rn" ]]; then
        gr="$(aws iam get-role --role-name "$rn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        if [[ $INC_TRUST -eq 1 && $INC_LASTUSED -eq 1 ]]; then
          printf '%s\n' "$line" | jq -c --argjson g "$gr" \
            '. + {
               AssumeRolePolicyDocument: ($g.Role.AssumeRolePolicyDocument // .AssumeRolePolicyDocument // null),
               RoleLastUsed: ($g.Role.RoleLastUsed // null)
             }'
        elif [[ $INC_TRUST -eq 1 ]]; then
          printf '%s\n' "$line" | jq -c --argjson g "$gr" \
            '. + {AssumeRolePolicyDocument: ($g.Role.AssumeRolePolicyDocument // .AssumeRolePolicyDocument // null)}'
        else
          printf '%s\n' "$line" | jq -c --argjson g "$gr" \
            '. + {RoleLastUsed: ($g.Role.RoleLastUsed // null)}'
        fi
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_ROLES_RAW") > "${TMP_ROLES_RAW}.gr" && mv "${TMP_ROLES_RAW}.gr" "$TMP_ROLES_RAW"
  fi

  # Attached role policies
  if [[ $INC_ATTACHED -eq 1 ]]; then
    echo "  Enriching roles with attached policies..."
    while IFS= read -r line; do
      rn="$(jq -r '.RoleName // empty' <<< "$line")"
      if [[ -n "$rn" ]]; then
        ap="$(aws iam list-attached-role-policies --role-name "$rn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        printf '%s\n' "$line" | jq -c --argjson a "$ap" '. + {AttachedPolicies: ($a.AttachedPolicies // [])}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_ROLES_RAW") > "${TMP_ROLES_RAW}.ap" && mv "${TMP_ROLES_RAW}.ap" "$TMP_ROLES_RAW"
  fi

  # Inline role policies (names and optionally docs)
  if [[ $INC_INLINE -eq 1 ]]; then
    echo "  Enriching roles with inline policies..."
    while IFS= read -r line; do
      rn="$(jq -r '.RoleName // empty' <<< "$line")"
      if [[ -n "$rn" ]]; then
        names_json="$(aws iam list-role-policies --role-name "$rn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        if [[ $INC_INLINE_DOCS -eq 1 ]]; then
          # fetch each inline policy doc
          docs='[]'
          for pn in $(printf '%s' "$names_json" | jq -r '.PolicyNames[]?'); do
            one="$(aws iam get-role-policy --role-name "$rn" --policy-name "$pn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
            docs="$(jq -c --arg rn "$rn" --arg pn "$pn" --argjson one "$one" \
              '. + [ {RoleName:$rn, PolicyName:$pn, PolicyDocument: ($one.PolicyDocument // null)} ]' \
              <<< "$docs")"
          done
          printf '%s\n' "$line" \
          | jq -c --argjson n "$names_json" --argjson d "$docs" \
              '. + {InlinePolicyNames: ($n.PolicyNames // []), InlinePolicies: $d}'
        else
          printf '%s\n' "$line" \
          | jq -c --argjson n "$names_json" '. + {InlinePolicyNames: ($n.PolicyNames // [])}'
        fi
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_ROLES_RAW") > "${TMP_ROLES_RAW}.ip" && mv "${TMP_ROLES_RAW}.ip" "$TMP_ROLES_RAW"
  fi

  # Instance profiles
  if [[ $INC_INST_PROFILES -eq 1 ]]; then
    echo "  Enriching roles with instance profiles..."
    while IFS= read -r line; do
      rn="$(jq -r '.RoleName // empty' <<< "$line")"
      if [[ -n "$rn" ]]; then
        ips="$(aws iam list-instance-profiles-for-role --role-name "$rn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
        printf '%s\n' "$line" | jq -c --argjson ip "$ips" '. + {InstanceProfiles: ($ip.InstanceProfiles // [])}'
      else
        printf '%s\n' "$line"
      fi
    done < <(jq -c . "$TMP_ROLES_RAW") > "${TMP_ROLES_RAW}.iprof" && mv "${TMP_ROLES_RAW}.iprof" "$TMP_ROLES_RAW"
  fi
fi

# --------------------------- Collect Policies -------------------
# Scope mapping for AWS CLI: Scope=All|AWS|Local (default All). We filter client-side for 'local' default.
SCOPE_FOR_CLI="All"
[[ "$POLICY_SCOPE" == "aws" ]]   && SCOPE_FOR_CLI="AWS"
[[ "$POLICY_SCOPE" == "local" ]] && SCOPE_FOR_CLI="All"   # we'll filter to customer managed after

echo "→ Listing IAM Policies (scope: $POLICY_SCOPE)"
aws iam list-policies --scope "$SCOPE_FOR_CLI" --only-attached false --profile "$PROFILE" --output json \
| jq -c '.Policies[]? | .' >> "$TMP_POLS_RAW" || true

# If policy-scope=local, filter to customer-managed only
if [[ "$POLICY_SCOPE" == "local" ]]; then
  jq -c 'select(.Arn | startswith("arn:aws:iam::"))' "$TMP_POLS_RAW" > "${TMP_POLS_RAW}.local" || true
  mv "${TMP_POLS_RAW}.local" "$TMP_POLS_RAW"
fi

# Optional policy enrichment: default version document
if [[ $INC_POLICY_DOCS -eq 1 && -s "$TMP_POLS_RAW" ]]; then
  echo "  Enriching policies with default version document..."
  while IFS= read -r line; do
    arn="$(jq -r '.Arn // empty' <<< "$line")"
    dv="$(jq -r '.DefaultVersionId // empty' <<< "$line")"
    if [[ -n "$arn" && -n "$dv" ]]; then
      gp="$(aws iam get-policy --policy-arn "$arn" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      gv="$(aws iam get-policy-version --policy-arn "$arn" --version-id "$dv" --profile "$PROFILE" --output json 2>/dev/null || echo '{}')"
      printf '%s\n' "$line" \
      | jq -c --argjson gp "$gp" --argjson gv "$gv" \
          '. + {
            DefaultVersion: ($gp.Policy.DefaultVersionId // .DefaultVersionId // null),
            DefaultVersionDocument: ($gv.PolicyVersion.Document // null)
          }'
    else
      printf '%s\n' "$line"
    fi
  done < <(jq -c . "$TMP_POLS_RAW") > "${TMP_POLS_RAW}.doc" && mv "${TMP_POLS_RAW}.doc" "$TMP_POLS_RAW"
fi

# --------------------------- Sanitize & Filters -----------------
TMP_ROLES="$(mktemp -t iam-roles.clean.XXXXXX.jsonl)"
TMP_POLS="$(mktemp -t iam-pols.clean.XXXXXX.jsonl)"
jq -c 'select(type=="object")' "$TMP_ROLES_RAW" > "$TMP_ROLES" || true
jq -c 'select(type=="object")' "$TMP_POLS_RAW"  > "$TMP_POLS"  || true

TMP_ROLES_F="$TMP_ROLES"
TMP_POLS_F="$TMP_POLS"

if [[ -n "$ROLE_NAME_CONTAINS" ]]; then
  jq --arg q "$ROLE_NAME_CONTAINS" -c 'select( (.RoleName // "") | test($q; "i") )' "$TMP_ROLES_F" > "${TMP_ROLES_F}.rname" || true
  TMP_ROLES_F="${TMP_ROLES_F}.rname"
fi

if [[ -n "$ROLE_TAG_CONTAINS" ]]; then
  jq --arg q "$ROLE_TAG_CONTAINS" -c 'select( [ .Tags[]?.Value | strings | test($q; "i") ] | any )' "$TMP_ROLES_F" > "${TMP_ROLES_F}.rtag" || true
  TMP_ROLES_F="${TMP_ROLES_F}.rtag"
fi

if [[ -n "$POLICY_NAME_CONTAINS" ]]; then
  jq --arg q "$POLICY_NAME_CONTAINS" -c 'select( (.PolicyName // "") | test($q; "i") )' "$TMP_POLS_F" > "${TMP_POLS_F}.pname" || true
  TMP_POLS_F="${TMP_POLS_F}.pname"
fi

COUNT_ROLES=$(jq -c 'select(type=="object")' "$TMP_ROLES_F" | wc -l | tr -d '[:space:]')
COUNT_POLS=$(jq -c 'select(type=="object")' "$TMP_POLS_F" | wc -l | tr -d '[:space:]')

# --------------------------- Emitters ---------------------------
emit_jsonl() {
  : > "$ROLES_JSONL"; : > "$POLS_JSONL"
  cat "$TMP_ROLES_F" >> "$ROLES_JSONL"
  cat "$TMP_POLS_F"  >> "$POLS_JSONL"
  echo "✅ Wrote JSONL:"
  echo "   • $ROLES_JSONL"
  echo "   • $POLS_JSONL"
}

emit_csv() {
  jsonl_to_csv "$TMP_ROLES_F" "$ROLES_CSV"
  jsonl_to_csv "$TMP_POLS_F"  "$POLS_CSV"
  echo "✅ Wrote CSV:"
  echo "   • $ROLES_CSV"
  echo "   • $POLS_CSV"
}

pretty_console() {
  echo
  echo "------------------------------------------------------------"
  echo " IAM Roles & Policies (profile: $PROFILE; IAM is global)"
  echo " Counts: roles=$COUNT_ROLES, policies=$COUNT_POLS (scope: $POLICY_SCOPE)"
  echo "------------------------------------------------------------"

  echo "Roles:"
  print_objects_console "$TMP_ROLES_F" "Role"

  echo "Policies:"
  print_objects_console "$TMP_POLS_F" "Policy"

  echo "Tip: use '-m jsonl' for raw JSONL, or '-m csv' for spreadsheets."
}

# --------------------------- Dispatch ---------------------------
case "$OUTPUT_MODE" in
  console) pretty_console ;;
  jsonl)   emit_jsonl ;;
  csv)     emit_csv ;;
  all)     pretty_console; echo; emit_jsonl; echo; emit_csv ;;
  *)       die "Invalid --mode '$OUTPUT_MODE' (use console|jsonl|csv|all)";;
esac
