#!/usr/bin/env bash
# build-and-push-ecr.sh
#
# Build multi-arch Docker images locally and push them to AWS ECR under :<SHA> and :<env> tags.
# Mirrors the GitHub Actions workflow naming, repos, and tagging conventions.
#
# Requirements (macOS):
#   - Docker Desktop (includes Buildx)
#   - AWS CLI v2 (logged in via SSO or env creds)
#   - jq
#   - git (for SHA discovery)
#
# Usage examples:
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --region us-east-1
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --env prod
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --project myapp
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --images django,caddy
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --sha "$(git rev-parse HEAD)"
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --no-env-tag
#   ./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --dry-run
#
# Flags (env vars still work but flags take precedence):
#   --profile <name>      AWS CLI profile (preferred over $AWS_PROFILE)
#   --region <region>     AWS region (default: us-east-1)
#   --project <name>      Project name (default: mow)
#   --env <name>          Environment name for moving tag and repo path (default: stage)
#   --sha <sha>           Override commit SHA (auto-detected if omitted)
#   --images <list>       Comma-separated subset to build (default: all)
#   --platforms <list>    Defaults to linux/amd64,linux/arm64
#   --no-env-tag          Do not push moving :<env> tag  (alias: --no-stage)
#   --dry-run             Print commands without executing
#   --no-cache            Disable registry cache for app images
#   --help                Show help
#
set -euo pipefail

# -------------------------
# Defaults
# -------------------------
AWS_REGION="${AWS_REGION:-us-east-1}"
AWS_PROFILE="${AWS_PROFILE:-${AWS_DEFAULT_PROFILE:-}}"

# Project and environment aware defaults
PROJECT="${PROJECT:-mow}"                            # can be overridden by --project
ENV_NAME="${ENV_NAME:-${ENVIRONMENT:-stage}}"        # can be overridden by --env

PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"
PUSH_ENV_TAG="${PUSH_ENV_TAG:-1}"
DRY_RUN="${DRY_RUN:-1}"
USE_CACHE="${USE_CACHE:-1}"
IMAGES="${IMAGES:-}"

print_help() {
  sed -n '1,120p' "$0"
}

# -------------------------
# Parse flags
# -------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)    AWS_PROFILE="$2"; shift 2;;
    --region)     AWS_REGION="$2"; shift 2;;
    --project)    PROJECT="$2"; shift 2;;
    --env)        ENV_NAME="$2"; shift 2;;
    --sha)        SHA="$2"; shift 2;;
    --images)     IMAGES="$2"; shift 2;;
    --platforms)  PLATFORMS="$2"; shift 2;;
    --no-env-tag) PUSH_ENV_TAG=0; shift;;
    --no-stage)   PUSH_ENV_TAG=0; shift;;          # backward-compat alias
    --dry-run)    DRY_RUN=1; shift;;
    --no-cache)   USE_CACHE=0; shift;;
    --help|-h)    print_help; exit 0;;
    *) echo "Unknown flag: $1" >&2; print_help; exit 1;;
  esac
done

# Build the repo prefix using the new structure: PROJECT/backend/ENV
REPO="${PROJECT}/backend/${ENV_NAME}"

# -------------------------
# Image matrix: name|context|dockerfile|target
# -------------------------
IMAGE_MATRIX=(
  "django|./django|./django/Dockerfile|production"
  "supercronic|./supercronic|./supercronic/Dockerfile|"
  "mkdocs|./mkdocs|./mkdocs/Dockerfile|"
  "caddy|.|./caddy/Dockerfile.deploy|"
  "postgres|./postgres|./postgres/Dockerfile.deploy|"
  "otelcol|./otelcol|./otelcol/Dockerfile.deploy|"
  "prometheus|./prometheus|./prometheus/Dockerfile.deploy|"
  "loki|./loki|./loki/Dockerfile.deploy|"
  "tempo|./tempo|./tempo/Dockerfile.deploy|"
  "grafana|./grafana|./grafana/Dockerfile.deploy|"
  "postgres-exporter|./postgres-exporter|./postgres-exporter/Dockerfile.deploy|"
)

# Filter by --images if provided
filter_matrix() {
  if [[ -z "${IMAGES:-}" ]]; then return 0; fi
  local want=",${IMAGES},"
  local out=()
  for row in "${IMAGE_MATRIX[@]}"; do
    local name; name=$(echo "$row" | cut -d '|' -f1)
    if [[ "$want" == *",${name},"* ]]; then out+=("$row"); fi
  done
  IMAGE_MATRIX=("${out[@]}")
}

# -------------------------
# Helpers
# -------------------------
run() { if [[ "$DRY_RUN" == "1" ]]; then echo "+ $*"; else eval "$@"; fi; }

die() { echo "❌ $*" >&2; exit 1; }

need(){ command -v "$1" >/dev/null 2>&1 || die "$1 is required."; }

ensure_tools() {
  need docker
  need jq
  need aws
}

aws_cmd() {
  if [[ -n "${AWS_PROFILE:-}" ]]; then
    aws --profile "$AWS_PROFILE" --region "$AWS_REGION" "$@"
  else
    aws --region "$AWS_REGION" "$@"
  fi
}

resolve_sha() {
  if [[ -z "${SHA:-}" ]]; then
    if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
      SHA=$(git rev-parse HEAD)
    else
      SHA="manual-$(date +%Y%m%d%H%M%S)"
    fi
  fi
}

resolve_account_and_ecr() {
  if [[ -z "${AWS_ACCOUNT_ID:-}" ]]; then
    AWS_ACCOUNT_ID=$(aws_cmd sts get-caller-identity --query Account --output text) || die "Could not resolve AWS account id (check AWS creds)."
  fi
  if [[ -z "${ECR_URI:-}" ]]; then
    ECR_URI="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
  fi
}

ensure_ecr_repo() {
  local name="$1"; local repo_path="${REPO}/${name}"
  if aws_cmd ecr describe-repositories --repository-names "$repo_path" >/dev/null 2>&1; then
    echo "ℹ️  ECR repo exists: $repo_path"
    return 0
  fi
  echo "ℹ️  Creating ECR repo: $repo_path"

  if [[ "$DRY_RUN" == "1" ]]; then
    echo "+ aws ecr create-repository --repository-name '$repo_path' --image-scanning-configuration scanOnPush=true --image-tag-mutability MUTABLE"
  else
    aws_cmd ecr create-repository \
      --repository-name "$repo_path" \
      --image-scanning-configuration scanOnPush=true \
      --image-tag-mutability MUTABLE >/dev/null

    # Tag the ECR repository
    local repo_arn="arn:aws:ecr:${AWS_REGION}:${AWS_ACCOUNT_ID}:repository/${repo_path}"
    aws_cmd ecr tag-resource \
      --resource-arn "$repo_arn" \
      --tags \
        Key=Name,Value="${PROJECT}-backend-ecr-${ENV_NAME}-${name}" \
        Key="${PROJECT}:project",Value="${PROJECT}" \
        Key="${PROJECT}:component",Value=backend \
        Key="${PROJECT}:environment",Value="${ENV_NAME}" \
        Key="${PROJECT}:service",Value="${name}" \
        Key="${PROJECT}:owner",Value=james \
        Key="${PROJECT}:managed-by",Value=gh-actions \
        Key="${PROJECT}:cost-center",Value=ops-aws-ec2 \
        Key="${PROJECT}:repo",Value="github.com/your-org/${PROJECT}-backend" >/dev/null
  fi
}

ensure_buildx() {
  docker buildx ls >/dev/null 2>&1 || die "Docker Buildx is not available. Update Docker Desktop."
  if ! docker buildx inspect >/dev/null 2>&1; then
    echo "ℹ️  Creating default buildx builder"
    run "docker buildx create --use"
  fi
}

build_and_push() {
  local name="$1" context="$2" file="$3" target="$4"
  local repo_path="${REPO}/${name}"
  local tag_sha="${ECR_URI}/${repo_path}:${SHA}"
  local tag_env="${ECR_URI}/${repo_path}:${ENV_NAME}"

  ensure_ecr_repo "$name"

  local args=(
    docker buildx build
    --platform "$PLATFORMS"
    --file "$file"
    --push
    --tag "$tag_sha"
  )
  if [[ "$PUSH_ENV_TAG" == "1" ]]; then args+=(--tag "$tag_env"); fi
  if [[ -n "$target" ]]; then args+=(--target "$target"); fi

  if [[ "$USE_CACHE" == "1" && ( "$name" == "django" || "$name" == "supercronic" || "$name" == "mkdocs" ) ]]; then
    local cache_ref="${ECR_URI}/${repo_path}:cache"
    args+=(--cache-from "type=registry,ref=${cache_ref}" --cache-to "type=registry,ref=${cache_ref},mode=max")
  fi

  # keep artifacts smaller like CI
  args+=(--provenance false --sbom false)

  args+=("$context")

  echo -e "
🚀 Building + pushing ${name}
  context: ${context}
  file:    ${file}
  target:  ${target:-<none>}
  tags:    ${tag_sha} ${PUSH_ENV_TAG:+and ${tag_env}}
  arch:    ${PLATFORMS}
  repo:    ${repo_path}
"

  if [[ "$DRY_RUN" == "1" ]]; then
    printf '+ ' && printf '%q ' "${args[@]}" && printf '\n'
  else
    "${args[@]}"
  fi
}

login_ecr() {
  echo "🔐 Logging in to ECR: ${ECR_URI}"
  if [[ "$DRY_RUN" == "1" ]]; then
    echo "+ aws ecr get-login-password --region '$AWS_REGION' | docker login --username AWS --password-stdin '$ECR_URI'"
  else
    aws_cmd ecr get-login-password | docker login --username AWS --password-stdin "$ECR_URI"
  fi
}

# -------------------------
# Main
# -------------------------
ensure_tools
resolve_sha
resolve_account_and_ecr
ensure_buildx

# Show who we are
echo "👤 AWS Account: $AWS_ACCOUNT_ID"
[[ -n "${AWS_PROFILE:-}" ]] && echo "🔧 AWS Profile: $AWS_PROFILE"
echo "🌎 Region:      $AWS_REGION"
echo "📂 Project:     $PROJECT"
echo "🌿 Env:         $ENV_NAME"
echo "🏷️  Repo prefix: ${REPO}"
echo "🧬 SHA:         $SHA"
echo "📦 Platforms:   $PLATFORMS"

login_ecr
filter_matrix

for row in "${IMAGE_MATRIX[@]}"; do
  IFS='|' read -r name context file target <<<"$row"
  build_and_push "$name" "$context" "$file" "$target"
done

if [[ "$DRY_RUN" == "1" ]]; then
  echo -e "\n💡 Dry run mode enabled — no images were actually built or pushed. Set DRY_RUN=0 to do it for real."
else
  echo -e "\n✅ All requested images built and pushed."
fi