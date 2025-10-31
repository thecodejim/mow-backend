#!/usr/bin/env bash
# apply-ecr-lifecycle.sh
# Apply an env-aware Amazon ECR lifecycle policy across repos under mow/backend/<ENV>/*.
#
# Policy behavior:
#   - Keep the last 25 images tagged with the moving env tag (:stage or :prod)
#   - Keep total images (any tag/untagged) <= 125  → ~100 non-env (e.g., SHA) remain
#
# Usage:
#   ./apply-ecr-lifecycle.sh --profile admin-cli-sso --region us-east-1 --env stage
#
# Notes:
#   - DRY_RUN defaults to 1 (no-op). Set DRY_RUN=0 to actually apply the policy.
#   - Repos auto-discovered under mow/backend/<ENV>/*
#   - macOS-safe (no mapfile/readarray, no read -d '')
set -euo pipefail

# Prevent AWS CLI from paging output (which can look like a hang)
export AWS_PAGER=""

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }

usage() {
  cat <<'USAGE'
Usage:
  apply-ecr-lifecycle.sh [--profile <name>] --region <region> --env <stage|prod> [--repo-root <path>]

Options:
  --profile <name>     AWS CLI profile (default: $AWS_PROFILE)
  --region <region>    AWS region (e.g., us-east-1)
  --env <name>         Environment (stage or prod)
  --repo-root <path>   ECR repo root without env (default: mow/backend)

Environment:
  DRY_RUN=1 (default)  Dry run (no changes)
  DRY_RUN=0            Actually apply lifecycle policies
USAGE
  exit 1
}

need aws
need jq

# ---------------- Argument parsing ----------------
PROFILE="${AWS_PROFILE:-}"
REGION=""
ENV_NAME=""
REPO_ROOT="mow/backend"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)   PROFILE="${2-}"; shift 2 ;;
    --region)    REGION="${2-}"; shift 2 ;;
    --env)       ENV_NAME="${2-}"; shift 2 ;;
    --repo-root) REPO_ROOT="${2-}"; shift 2 ;;
    -h|--help)   usage ;;
    *)
      echo "❌ Unexpected argument: $1"
      usage
      ;;
  esac
done

[[ -n "$PROFILE" ]]   || { echo "❌ No profile provided and \$AWS_PROFILE is not set."; usage; }
[[ -n "$REGION"  ]]   || { echo "❌ Region is required. Use --region <region>"; usage; }
[[ -n "$ENV_NAME" ]]  || { echo "❌ --env is required (stage or prod)."; usage; }
[[ "$ENV_NAME" =~ ^(stage|prod)$ ]] || { echo "❌ --env must be 'stage' or 'prod'."; usage; }

DRY="${DRY_RUN:-1}"

REPO_PREFIX="${REPO_ROOT}/${ENV_NAME}/"

echo "🔍 Using profile:   $PROFILE"
echo "🌎 Region:          $REGION"
echo "🌿 Environment:     $ENV_NAME"
echo "📂 ECR repo root:   $REPO_ROOT"
echo "🔎 Repo prefix:     $REPO_PREFIX"
echo "🧪 DRY_RUN:         ${DRY} (1 = no-op, 0 = apply)"
echo

# ---------------- Discover repos ----------------
REPOS_JSON="$(aws ecr describe-repositories \
  --region "$REGION" \
  --profile "$PROFILE" \
  --query 'repositories[].repositoryName' \
  --output json 2>/dev/null || true)"

if [[ -z "$REPOS_JSON" || "$REPOS_JSON" == "null" ]]; then
  echo "❌ Unable to list ECR repositories (permission/region issue)."
  exit 1
fi

TARGET_REPOS=()
for R in $(echo "$REPOS_JSON" | jq -r '.[]'); do
  case "$R" in
    ${REPO_PREFIX}*)
      TARGET_REPOS+=("$R")
      ;;
  esac
done

if [[ ${#TARGET_REPOS[@]} -eq 0 ]]; then
  echo "⚠️  No ECR repos found under prefix: ${REPO_PREFIX}"
  exit 0
fi

echo "Found ${#TARGET_REPOS[@]} repo(s):"
for r in "${TARGET_REPOS[@]}"; do echo "  • $r"; done
echo

# ---------------- Build lifecycle policy (mac-safe heredoc) ----------------
POLICY="$(cat <<JSON
{
  "rules": [
    {
      "rulePriority": 1,
      "description": "Keep last 25 ${ENV_NAME} moving tags; expire older",
      "selection": {
        "tagStatus": "tagged",
        "tagPrefixList": ["${ENV_NAME}"],
        "countType": "imageCountMoreThan",
        "countNumber": 25
      },
      "action": { "type": "expire" }
    },
    {
      "rulePriority": 2,
      "description": "Keep total images <= 125 (~100 non-env + 25 env)",
      "selection": {
        "tagStatus": "any",
        "countType": "imageCountMoreThan",
        "countNumber": 125
      },
      "action": { "type": "expire" }
    }
  ]
}
JSON
)"

# ---------------- DRY RUN ----------------
if [[ "$DRY" != "0" ]]; then
  echo "💡 DRY_RUN=1 — would apply this policy:"
  echo
  echo "$POLICY" | jq .
  echo
  echo "Targets:"
  for r in "${TARGET_REPOS[@]}"; do echo "  • $r"; done
  echo
  echo "Set DRY_RUN=0 to apply."
  exit 0
fi

# ---------------- Apply policy ----------------
echo "📝 Applying lifecycle policy..."
for REPO in "${TARGET_REPOS[@]}"; do
  echo -n "  • $REPO ... "
  aws ecr put-lifecycle-policy \
    --repository-name "$REPO" \
    --lifecycle-policy-text "$POLICY" \
    --region "$REGION" \
    --profile "$PROFILE" >/dev/null
  echo "✅"
done

echo "✅ Lifecycle policy applied to ${#TARGET_REPOS[@]} repo(s)."
