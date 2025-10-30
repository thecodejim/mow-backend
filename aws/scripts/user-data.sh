#!/usr/bin/env bash
# Bootstrap an Ubuntu 24.04 (ARM64) EC2 for the mow backend ().
# Safe to re-run (idempotent-ish). Exits on first error.

set -euo pipefail
set -x
export DEBIAN_FRONTEND=noninteractive
export PATH="/usr/local/bin:/usr/bin:/bin:/snap/bin:$PATH"

# -----------------------
# Config
# -----------------------
REGION="__REGION__"
PROJECT="__PROJECT__"
ENVIRONMENT="__ENVIRONMENT__"
APP_DIR="/opt/app"
S3_BUCKET="__PROJECT__-bootstrap-artifacts-__REGION__"
S3_KEY="__PROJECT__/backend/__ENVIRONMENT__/bootstrap-bundle.zip"

# -----------------------
# Basic OS setup
# -----------------------
apt-get update -y
apt-get upgrade -y
apt-get install -y ca-certificates curl gnupg lsb-release jq unzip

# -----------------------
# Mount Postgres EBS Volume
# -----------------------
MOUNT_POINT="/mnt/postgres-data"
FILESYSTEM_TYPE="xfs"

# Find the data volume (disk with no partitions)
echo "Detecting data volume (disk with no partitions)..."

DEVICE_PATH=""
for dev in /dev/nvme*n1; do
    if ! lsblk "$dev" | grep -q part; then
        DEVICE_PATH="$dev"
        echo "Found data disk: $DEVICE_PATH"
        break
    fi
done

if [ -z "$DEVICE_PATH" ] || [ ! -b "$DEVICE_PATH" ]; then
    echo "ERROR: No unpartitioned data disk found" >&2
    echo "Available devices:"
    lsblk -o NAME,SIZE,TYPE
    exit 1
fi

# Wait for the device to be available
while [ ! -b "${DEVICE_PATH}" ]; do
  echo "Waiting for device ${DEVICE_PATH}..."
  sleep 2
done

# Check if the device is already formatted
if ! blkid -s TYPE -o value "${DEVICE_PATH}" | grep -q "${FILESYSTEM_TYPE}"; then
  echo "Device ${DEVICE_PATH} is not formatted. Formatting as ${FILESYSTEM_TYPE}..."
  mkfs.${FILESYSTEM_TYPE} "${DEVICE_PATH}"
else
  echo "Device ${DEVICE_PATH} is already formatted."
fi

# Check if the mount point is already in fstab
if ! grep -q " ${MOUNT_POINT} " /etc/fstab; then
  echo "Adding ${MOUNT_POINT} to /etc/fstab..."
  DEVICE_UUID=$(blkid -s UUID -o value "${DEVICE_PATH}")
  echo "UUID=${DEVICE_UUID}  ${MOUNT_POINT}  ${FILESYSTEM_TYPE}  defaults,nofail  0  2" >> /etc/fstab
else
  echo "${MOUNT_POINT} already in /etc/fstab."
fi

# Create the mount point directory and mount the volume
mkdir -p "${MOUNT_POINT}"
mount -a
echo "Device ${DEVICE_PATH} mounted to ${MOUNT_POINT}."

# AWS CLI v2 (snap)
if ! command -v aws >/dev/null 2>&1; then
  snap install aws-cli --classic
fi

# SSM Agent (snap)
if ! systemctl is-enabled --quiet snap.amazon-ssm-agent.amazon-ssm-agent.service 2>/dev/null; then
  snap install amazon-ssm-agent --classic || true
  systemctl enable --now snap.amazon-ssm-agent.amazon-ssm-agent.service || true
fi

# Docker Engine + Compose v2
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
# App dir & bootstrap from S3
# -----------------------
mkdir -p "$APP_DIR"
chown ubuntu:ubuntu "$APP_DIR"

# --- Bootstrap from S3 (force an absolute /tmp path) ---
TMP_DIR="$(mktemp -d /tmp/mow-bundle.XXXXXXXX)"
aws s3 cp "s3://${S3_BUCKET}/${S3_KEY}" "$TMP_DIR/bundle.zip" --region "$REGION"
# Fix ownership and permissions
chown ubuntu:ubuntu "$TMP_DIR" "$TMP_DIR/bundle.zip"
chmod 644 "$TMP_DIR/bundle.zip"
# sanity check the file exists and is non-empty
test -s "$TMP_DIR/bundle.zip"
sudo -u ubuntu unzip -o "$TMP_DIR/bundle.zip" -d "$APP_DIR"
sudo -u ubuntu chmod +x "$APP_DIR/ssm-to-env.sh"

# -----------------------
# Export env from SSM → .env
# -----------------------
if [ ! -x "$APP_DIR/ssm-to-env.sh" ]; then
  echo "ERROR: Missing or non-executable $APP_DIR/ssm-to-env.sh" >&2
  exit 1
fi
sudo -u ubuntu "$APP_DIR/ssm-to-env.sh" --region "$REGION" --project "$PROJECT" --environment "$ENVIRONMENT" --out-file "$APP_DIR/.env"

# -----------------------
# ECR login + compose (as ubuntu)
# -----------------------
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text --region "$REGION")"
ECR_URI="$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com"

# login to ECR *as ubuntu* so its docker config has creds
sudo -u ubuntu env REGION="$REGION" ECR_URI="$ECR_URI" PATH="$PATH" bash -lc '
  aws ecr get-login-password --region "$REGION" \
    | docker login --username AWS --password-stdin "$ECR_URI"
'

# persist ECR_URI for compose and future ad-hoc use
echo "ECR_URI=$ECR_URI" | sudo -u ubuntu tee -a "$APP_DIR/.env" >/dev/null

# always point compose at the app dir (so it reads that .env)
DC="docker compose \
  --project-directory \"$APP_DIR\" \
  -f \"$APP_DIR/docker-compose.base.yml\" \
  -f \"$APP_DIR/docker-compose.prod.yml\" \
  -f \"$APP_DIR/docker-compose.deploy.yml\""

# run all compose commands as ubuntu *with* ECR_URI in env
sudo -u ubuntu env ECR_URI="$ECR_URI" PROJECT="$PROJECT" ENVIRONMENT="$ENVIRONMENT" bash -lc "$DC pull"
sudo -u ubuntu env ECR_URI="$ECR_URI" PROJECT="$PROJECT" ENVIRONMENT="$ENVIRONMENT" bash -lc "$DC up -d postgres"
sudo -u ubuntu env ECR_URI="$ECR_URI" PROJECT="$PROJECT" ENVIRONMENT="$ENVIRONMENT" bash -lc "$DC run --rm django-migrate"
sudo -u ubuntu env ECR_URI="$ECR_URI" PROJECT="$PROJECT" ENVIRONMENT="$ENVIRONMENT" bash -lc "$DC run --rm django-collectstatic"
sudo -u ubuntu env ECR_URI="$ECR_URI" PROJECT="$PROJECT" ENVIRONMENT="$ENVIRONMENT" bash -lc "$DC run --rm django-bootstrap-admin"
sudo -u ubuntu env ECR_URI="$ECR_URI" PROJECT="$PROJECT" ENVIRONMENT="$ENVIRONMENT" bash -lc "$DC up -d --force-recreate"

# -----------------------
# Create systemd service for auto-restart and boot persistence
# -----------------------
cat > /etc/systemd/system/mow.service << EOF
[Unit]
Description=Mow Backend Compose Stack
After=network.target docker.service
Requires=docker.service

[Service]
WorkingDirectory=$APP_DIR
Environment=ECR_URI=$ECR_URI
ExecStart=/usr/bin/docker compose --project-directory $APP_DIR -f docker-compose.base.yml -f docker-compose.prod.yml -f docker-compose.deploy.yml up -d
ExecStop=/usr/bin/docker compose --project-directory $APP_DIR -f docker-compose.base.yml -f docker-compose.prod.yml -f docker-compose.deploy.yml down
Restart=always
User=ubuntu

[Install]
WantedBy=multi-user.target
EOF

# Enable and start the systemd service
systemctl daemon-reload
systemctl enable mow.service

echo "✅ first-boot S3 bootstrap completed successfully."
