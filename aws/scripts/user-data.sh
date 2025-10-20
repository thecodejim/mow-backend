#!/usr/bin/env bash
# user-data.sh
# Bootstrap an Ubuntu 24.04 (ARM64) EC2 for the mow-3-0 backend (stage).
# - Installs AWS CLI v2 (snap), Docker Engine + Compose v2 (Docker apt repo)
# - Sets up SSM Agent, SSH deploy key for private GitHub, clones repo
# - Exports env from SSM to .env
# - Runs one-shot Django tasks (migrate, collectstatic)
# - Starts long-running services (caddy, django)
#
# Safe to re-run (idempotent-ish). Exits on first error.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/bin:/usr/bin:/bin:/snap/bin:$PATH"

# -----------------------
# Config (adjust if needed)
# -----------------------
# TODO: pass this stuff in and do not hard code it.
REGION="us-east-1"
PROJECT="mow_3_0"
ENVIRONMENT="stage"

APP_DIR="/opt/app"
REPO_SSH="git@github.com:thecodejim/mow-backend.git"  # SSH URL (private repo)
SSM_DEPLOY_KEY="/mow_3_0/backend/deploy/stage/GH_DEPLOY_KEY"  # SecureString with private key

COMPOSE_FILES=(-f docker-compose.base.yml -f docker-compose.prod.yml)

# -----------------------
# Basic OS setup
# -----------------------
apt-get update -y
apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg lsb-release git jq unzip

# AWS CLI v2 (snap)
if ! command -v aws >/dev/null 2>&1; then
  snap install aws-cli --classic
fi

# SSM Agent (snap)
if ! systemctl is-enabled --quiet snap.amazon-ssm-agent.amazon-ssm-agent.service 2>/dev/null; then
  snap install amazon-ssm-agent --classic || true
  systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service || true
fi

# Docker Engine + Compose v2 from Docker's official apt repo
if ! command -v docker >/dev/null 2>&1; then
  apt-get remove -y docker docker.io containerd runc || true
  install -m 0755 -d /etc/apt/keyrings
  if [ ! -f /etc/apt/keyrings/docker.gpg ]; then
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
  fi
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" >/etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
fi

# Ensure ubuntu user can run docker
if id -nG ubuntu | grep -qw docker; then
  :
else
  usermod -aG docker ubuntu || true
fi

# -----------------------
# App dir
# -----------------------
mkdir -p "$APP_DIR"
chown ubuntu:ubuntu "$APP_DIR"

# -----------------------
# SSH deploy key from SSM and GitHub known_hosts
# -----------------------
mkdir -p /home/ubuntu/.ssh
chmod 700 /home/ubuntu/.ssh

# Fetch deploy key (SecureString) and write to id_ed25519
aws ssm get-parameter \
  --name "$SSM_DEPLOY_KEY" \
  --with-decryption \
  --region "$REGION" \
  --query 'Parameter.Value' \
  --output text > /home/ubuntu/.ssh/id_ed25519

chmod 600 /home/ubuntu/.ssh/id_ed25519
chown ubuntu:ubuntu /home/ubuntu/.ssh/id_ed25519

# Add GitHub to known_hosts
if ! grep -q "github.com" /home/ubuntu/.ssh/known_hosts 2>/dev/null; then
  ssh-keyscan -H github.com >> /home/ubuntu/.ssh/known_hosts
fi
chmod 644 /home/ubuntu/.ssh/known_hosts
chown ubuntu:ubuntu /home/ubuntu/.ssh/known_hosts

# -----------------------
# Clone or update repo
# -----------------------
if [ ! -d "$APP_DIR/.git" ]; then
  sudo -u ubuntu GIT_SSH_COMMAND='ssh -i /home/ubuntu/.ssh/id_ed25519 -o IdentitiesOnly=yes' \
    git clone "$REPO_SSH" "$APP_DIR"
else
  pushd "$APP_DIR" >/dev/null
  sudo -u ubuntu GIT_SSH_COMMAND='ssh -i /home/ubuntu/.ssh/id_ed25519 -o IdentitiesOnly=yes' \
    git pull --ff-only
  popd >/dev/null
fi

# -----------------------
# Export env from SSM → .env
# -----------------------
if [ ! -x "$APP_DIR/aws/scripts/ssm-to-env.sh" ]; then
  echo "ERROR: Missing or non-executable $APP_DIR/aws/scripts/ssm-to-env.sh" >&2
  exit 1
fi

sudo -u ubuntu "$APP_DIR/aws/scripts/ssm-to-env.sh" - "$REGION" "$PROJECT" "$ENVIRONMENT" "$APP_DIR/.env"

# -----------------------
# Build/pull images and run one-shots (migrate + collectstatic)
# -----------------------
pushd "$APP_DIR" >/dev/null

# Pull bases and build images (safe to re-run)
sudo -u ubuntu docker compose "${COMPOSE_FILES[@]}" pull || true
sudo -u ubuntu docker compose "${COMPOSE_FILES[@]}" build --pull

# Bring Postgres up first for healthchecks
sudo -u ubuntu docker compose "${COMPOSE_FILES[@]}" up -d postgres || true

# Run DB migrations once per deploy
sudo -u ubuntu docker compose "${COMPOSE_FILES[@]}" run --rm django-migrate

# Collect static files once per deploy
sudo -u ubuntu docker compose "${COMPOSE_FILES[@]}" run --rm django-collectstatic

# Bring up the app
sudo -u ubuntu docker compose "${COMPOSE_FILES[@]}" up -d

popd >/dev/null

echo "✅ user-data completed successfully."