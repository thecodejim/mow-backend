#!/usr/bin/env bash
# github-delete-workflow-runs.sh
# Lists and deletes GitHub Actions workflow runs for a repository using GitHub CLI (`gh`).
#
# Usage:
#   ./github-delete-workflow-runs.sh --owner my-org --repo webapp
#   OWNER=my-org REPO=webapp ./github-delete-workflow-runs.sh
#
# Examples:
#   ./github-delete-workflow-runs.sh --owner my-org --repo webapp
#   DRY_RUN=0 ./github-delete-workflow-runs.sh --owner my-org --repo webapp
#   OWNER=my-org REPO=webapp ./github-delete-workflow-runs.sh --branch main --status completed
#   ./github-delete-workflow-runs.sh --owner my-org --repo webapp --before 2025-01-01
#
# Notes:
#   - DRY_RUN defaults to 1 (no-op). Set DRY_RUN=0 to actually delete.
#   - You must be authenticated: `gh auth login`
#   - Requires `gh` and `jq`.
#   - Optionally set GH_HOST for GitHub Enterprise (default: github.com)
#   - By default this script targets runs with status "completed". Use --status to change.

set -euo pipefail

need() { command -v "$1" >/dev/null 2>&1 || { echo "❌ Missing dependency: $1"; exit 1; }; }

usage() {
  cat <<'USAGE'
Usage:
  github-delete-workflow-runs.sh [--owner <owner>] [--repo <name>] [--branch <name>] [--status <status>] [--before <YYYY-MM-DD>] [--host <gh-host>]

Options:
  --owner <owner>        Repository owner/organization (default: $OWNER)
  --repo <name>          Repository name (default: $REPO)
  --branch <name>        Only runs from this branch (head_branch)
  --status <status>      Run status to match (e.g., completed, queued, in_progress) (default: completed)
  --before <YYYY-MM-DD>  Only runs created before this date (UTC)
  --host <gh-host>       GitHub host (default: $GH_HOST or "github.com")
  -h, --help             Show this help

Environment:
  OWNER=<owner>          Default owner if --owner not provided
  REPO=<name>            Default repo if --repo not provided
  GH_HOST=<host>         Default GitHub host (e.g., github.mycorp.com)
  DRY_RUN=1 (default)    Dry run (no deletions)
  DRY_RUN=0              Actually delete runs

Examples:
  ./github-delete-workflow-runs.sh --owner my-org --repo webapp
  OWNER=my-org REPO=webapp ./github-delete-workflow-runs.sh --branch main
  DRY_RUN=0 ./github-delete-workflow-runs.sh --owner my-org --repo webapp --before 2025-01-01
USAGE
  exit 1
}

need gh
need jq

# ---------------- Argument parsing ----------------
OWNER_ARG="${OWNER:-}"
REPO_ARG="${REPO:-}"
BRANCH_FILTER=""
STATUS_FILTER="completed"
BEFORE_DATE=""   # YYYY-MM-DD
GH_HOST="${GH_HOST:-github.com}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --owner)   OWNER_ARG="${2-}"; shift 2 ;;
    --repo)    REPO_ARG="${2-}"; shift 2 ;;
    --branch)  BRANCH_FILTER="${2-}"; shift 2 ;;
    --status)  STATUS_FILTER="${2-}"; shift 2 ;;
    --before)  BEFORE_DATE="${2-}"; shift 2 ;;
    --host)    GH_HOST="${2-}"; shift 2 ;;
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

echo "📦 Repository:   $OWNER_ARG/$REPO_ARG"
echo "🌐 Host:         $GH_HOST"
[[ -n "$BRANCH_FILTER" ]] && echo "🌿 Branch:       $BRANCH_FILTER"
[[ -n "$STATUS_FILTER" ]] && echo "📋 Status:       $STATUS_FILTER"
[[ -n "$BEFORE_DATE"  ]] && echo "⏳ Before:       $BEFORE_DATE (UTC)"
echo "🧪 Mode:         $([[ "$DRY" != "0" ]] && echo 'DRY RUN' || echo 'DELETE')"
echo

# ---------------- Auth check ----------------
if ! gh auth status --hostname "$GH_HOST" >/dev/null 2>&1; then
  echo "❌ Not authenticated to $GH_HOST. Run: gh auth login --hostname $GH_HOST"
  exit 1
fi

# ---------------- Fetch runs ----------------
# Use --paginate with a query to stream each run object one per line.
echo "🔍 Fetching workflow runs (this may take a moment for large repos)..."
RUNS_STREAM="$(gh api \
  --hostname "$GH_HOST" \
  -H "Accept: application/vnd.github+json" \
  --paginate "repos/${OWNER_ARG}/${REPO_ARG}/actions/runs?per_page=100" \
  -q '.workflow_runs[]' 2>/dev/null || true)"

if [[ -z "$RUNS_STREAM" ]]; then
  echo "❌ No runs returned (or access denied)."
  exit 1
fi

# Build cutoff ISO timestamp if provided
CUTOFF=""
if [[ -n "$BEFORE_DATE" ]]; then
  CUTOFF="${BEFORE_DATE}T00:00:00Z"
fi

# Filter and collect IDs using robust jq --arg variables
IDS=($(echo "$RUNS_STREAM" | jq -r \
  --arg status "$STATUS_FILTER" \
  --arg branch "$BRANCH_FILTER" \
  --arg cutoff "$CUTOFF" '
    select(($status == "" or .status == $status))
    | select(($branch == "" or .head_branch == $branch))
    | select(($cutoff == "" or .created_at < $cutoff))
    | .id
  '))

COUNT="${#IDS[@]}"
if [[ "$COUNT" -eq 0 ]]; then
  echo "ℹ️  No matching workflow runs found."
  exit 0
fi

echo "📜 Summary (id, status, conclusion, event, head_branch, created_at):"
echo "$RUNS_STREAM" | jq -r \
  --arg status "$STATUS_FILTER" \
  --arg branch "$BRANCH_FILTER" \
  --arg cutoff "$CUTOFF" '
    select(($status == "" or .status == $status))
    | select(($branch == "" or .head_branch == $branch))
    | select(($cutoff == "" or .created_at < $cutoff))
    | {id,status,conclusion,event,head_branch,created_at}
  '
echo

# ---------------- Dry run semantics ----------------
if [[ "$DRY" != "0" ]]; then
  echo "💡 DRY_RUN=1 (default): would delete ${COUNT} workflow run(s)."
  echo "   Set DRY_RUN=0 to actually perform deletions."
  exit 0
fi

# ---------------- Deletions ----------------
for id in "${IDS[@]}"; do
  echo "----------------------------------------"
  echo "🧹 Deleting workflow run ID: $id"
  # DELETE /repos/{owner}/{repo}/actions/runs/{run_id}
  if gh api \
      --hostname "$GH_HOST" \
      -H "Accept: application/vnd.github+json" \
      -X DELETE "repos/${OWNER_ARG}/${REPO_ARG}/actions/runs/${id}" >/dev/null; then
    echo "✅ Deleted run $id"
  else
    echo "✗ Failed to delete run $id"
  fi
done

echo "🎉 Done. Deleted ${COUNT} workflow run(s)."
