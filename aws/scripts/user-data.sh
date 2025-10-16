#!/usr/bin/env bash
set -euo pipefail

REGION="us-east-1" # TODO: pass this in
PROJECT="mow_3_0" # TODO: pass this in
ENV="stage" # TODO: pass this in
APP_DIR="/opt/app"
REPO_SSH="git@github.com:thecodejim/mow-backend.git" # TODO: pass this in
SSM_DEPLOY_KEY="/mow_3_0/backend/deploy/stage/GH_DEPLOY_KEY" # TODO: pass this in

export DEBIAN_FRONTEND=noninteractive

# System updates & basics
apt-get update -y
apt-get upgrade -y
apt-get install -y git awscli ca-certificates curl gnupg lsb-release

# Install / enable SSM Agent (for Session Manager)
snap install amazon-ssm-agent --classic
systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service || true

# Install Docker Engine + compose plugin (Ubuntu 24.04)
apt-get install -y docker.io docker-compose-plugin
systemctl enable --now docker
usermod -aG docker ubuntu || true

# Prepare app dir
mkdir -p "$APP_DIR"
chown ubuntu:ubuntu "$APP_DIR"

# --- Configure SSH for GitHub with Deploy Key from SSM ---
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
ssh-keyscan -H github.com >> /home/ubuntu/.ssh/known_hosts
chmod 644 /home/ubuntu/.ssh/known_hosts
chown ubuntu:ubuntu /home/ubuntu/.ssh/known_hosts

# --- Clone or update repo over SSH ---
if [[ ! -d "$APP_DIR/.git" ]]; then
  sudo -u ubuntu GIT_SSH_COMMAND='ssh -i /home/ubuntu/.ssh/id_ed25519 -o IdentitiesOnly=yes' \
    git clone "$REPO_SSH" "$APP_DIR"
else
  cd "$APP_DIR"
  sudo -u ubuntu GIT_SSH_COMMAND='ssh -i /home/ubuntu/.ssh/id_ed25519 -o IdentitiesOnly=yes' \
    git pull --ff-only
fi

# --- Export env from SSM to .env (stage) ---
if [[ ! -x "$APP_DIR/aws/scripts/ssm-export-env.sh" ]]; then
  echo "Missing ssm-export-env.sh at $APP_DIR/aws/scripts/" >&2
  exit 1
fi

sudo -u ubuntu "$APP_DIR/aws/scripts/ssm-export-env.sh" - "$REGION" "$PROJECT" "$ENV" "$APP_DIR/.env"

# --- Build/pull images and run one-shot tasks (migrate + collectstatic) ---

cd "$APP_DIR"

# Pull bases and build images (safe to re-run)
sudo -u ubuntu docker compose -f docker-compose.base.yml -f docker-compose.prod.yml pull || true
sudo -u ubuntu docker compose -f docker-compose.base.yml -f docker-compose.prod.yml build --pull

# Start Postgres first so healthchecks pass.
sudo -u ubuntu docker compose -f docker-compose.base.yml -f docker-compose.prod.yml up -d postgres || true

# Run DB migrations once per deploy (idempotent)
sudo -u ubuntu docker compose -f docker-compose.base.yml -f docker-compose.prod.yml run --rm django-migrate

# Collect static files once per deploy
sudo -u ubuntu docker compose -f docker-compose.base.yml -f docker-compose.prod.yml run --rm django-collectstatic

# Bring up the app
sudo -u ubuntu docker compose -f docker-compose.base.yml -f docker-compose.prod.yml up -d

echo "User-data completed successfully."
