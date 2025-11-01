#!/usr/bin/env bash
# github-delete-deployments.sh
# Lists and deletes GitHub deployments for a repository using GitHub CLI (`gh`).
#
# Usage:
#   ./github-delete-deployments.sh --owner my-org --repo webapp
#   OWNER=my-org REPO=webapp ./github-delete-deployments.sh
#
# Examples:
#   ./github-delete-deployments.sh --owner my-org --repo webapp
#   DRY_RUN=0 ./github-delete-deployments.sh --owner my-org --repo webapp
#   OWNER=my-org REPO=webapp ./github-delete-deployments.sh --env staging
#
# Notes:
#   - DRY_RUN defaults to 1 (no-op). Set DRY_RUN=0 to actually delete.
#   - You must be authenticated: `gh auth login`
#   - Requires `gh` and `jq`.
#   - Optionally set GH_HOST for GitHub Enterprise (default: github.com)

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }

usage() {
  cat <<'USAGE'
Usage:
  github-delete-deployments.sh [--owner <owner>] [--repo <name>] [--env <environment>] [--host <gh-host>]

Options:
  --owner <owner>        Repository owner/organization (default: $OWNER)
  --repo <name>          Repository name (default: $REPO)
  --env <environment>    Only delete deployments in this environment (exact match)
  --host <gh-host>       GitHub host (default: $GH_HOST or "github.com")
  -h, --help             Show this help

Environment:
  OWNER=<owner>          Default owner if --owner not provided
  REPO=<name>            Default repo if --repo not provided
  GH_HOST=<host>         Default GitHub host (e.g., github.mycorp.com)
  DRY_RUN=1 (default)    Dry run (no deletions)
  DRY_RUN=0              Actually delete deployments

Examples:
  ./github-delete-deployments.sh --owner my-org --repo webapp
  OWNER=my-org REPO=webapp ./github-delete-deployments.sh --env staging
  DRY_RUN=0 ./github-delete-deployments.sh --owner my-org --repo webapp
USAGE
  exit 1
}

need gh
need jq

# ---------------- Argument parsing ----------------
OWNER_ARG="${OWNER:-}"
REPO_ARG="${REPO:-}"
ENV_FILTER=""
GH_HOST="${GH_HOST:-github.com}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --owner) OWNER_ARG="${2-}"; shift 2 ;;
    --repo)  REPO_ARG="${2-}"; shift 2 ;;
    --env)   ENV_FILTER="${2-}"; shift 2 ;;
    --host)  GH_HOST="${2-}"; shift 2 ;;
    -h|--help) usage ;;
    *)
      echo "❌ Unexpected argument: $1"
      usage
      ;;
  esac
done

[[ -n "$OWNER_ARG" ]] || { echo "❌ Owner is required. Use --owner <owner> or set \$OWNER"; usage; }
[[ -n "$REPO_ARG"  ]] || { echo "❌ Repo is required. Use --repo <name> or set \$REPO"; usage; }

DRY="${DRY_RUN:-1}"

echo "📦 Repository:  $OWNER_ARG/$REPO_ARG"
echo "🌐 Host:        $GH_HOST"
[[ -n "$ENV_FILTER" ]] && echo "🏷️  Environment: $ENV_FILTER"
echo "🧪 Mode:        $([[ "$DRY" != "0" ]] && echo 'DRY RUN' || echo 'DELETE')"
echo

# ---------------- Auth check ----------------
if ! gh auth status --hostname "$GH_HOST" >/dev/null 2>&1; then
  echo "❌ Not authenticated to $GH_HOST. Run: gh auth login --hostname $GH_HOST"
  exit 1
fi

# ---------------- Fetch deployments ----------------
echo "🔍 Fetching deployments..."
DEPLOYMENTS_JSON="$(gh api \
  --hostname "$GH_HOST" \
  -H "Accept: application/vnd.github+json" \
  --paginate "repos/${OWNER_ARG}/${REPO_ARG}/deployments" 2>/dev/null || true)"

if [[ -z "$DEPLOYMENTS_JSON" || "$DEPLOYMENTS_JSON" == "null" ]]; then
  echo "❌ No deployments returned (or access denied)."
  exit 1
fi

# Optionally filter by environment and collect IDs
if [[ -n "$ENV_FILTER" ]]; then
  IDS=($(echo "$DEPLOYMENTS_JSON" | jq -r --arg env "$ENV_FILTER" '.[] | select(.environment==$env) | .id'))
else
  IDS=($(echo "$DEPLOYMENTS_JSON" | jq -r '.[].id'))
fi

COUNT="${#IDS[@]}"
if [[ "$COUNT" -eq 0 ]]; then
  echo "ℹ️  No matching deployments found."
  exit 0
fi

echo "📜 Summary (id, environment, created_at):"
if [[ -n "$ENV_FILTER" ]]; then
  echo "$DEPLOYMENTS_JSON" | jq -r --arg env "$ENV_FILTER" '.[] | select(.environment==$env) | {id,environment,created_at}'
else
  echo "$DEPLOYMENTS_JSON" | jq -r '.[] | {id,environment,created_at}'
fi
echo

# ---------------- Dry run semantics ----------------
if [[ "$DRY" != "0" ]]; then
  echo "💡 DRY_RUN=1 (default): would mark INACTIVE and delete ${COUNT} deployment(s)."
  echo "   Set DRY_RUN=0 to actually perform deletions."
  exit 0
fi

# ---------------- Deletions ----------------
for id in "${IDS[@]}"; do
  echo "----------------------------------------"
  echo "🗂  Deployment ID: $id"

  echo "⛔ Marking deployment INACTIVE..."
  gh api \
    --hostname "$GH_HOST" \
    -H "Accept: application/vnd.github+json" \
    -X POST "repos/${OWNER_ARG}/${REPO_ARG}/deployments/${id}/statuses" \
    -f state=inactive >/dev/null
  echo "✓ Marked INACTIVE"

  echo "🗑️  Deleting deployment..."
  gh api \
    --hostname "$GH_HOST" \
    -H "Accept: application/vnd.github+json" \
    -X DELETE "repos/${OWNER_ARG}/${REPO_ARG}/deployments/${id}" >/dev/null
  echo "✅ Deleted deployment $id"
done

echo "🎉 Done. Deleted ${COUNT} deployment(s)."
