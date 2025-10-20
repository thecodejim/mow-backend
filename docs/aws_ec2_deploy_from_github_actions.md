Absolutely—here’s your guide updated for the **new flow** and **new ECR repos**, with **minimal changes** to keep your diff small. I’ve only touched the parts that needed changes (ECR repos, deploy compose, workflow notes). Everything else is unchanged.

---

# GitHub Actions + AWS Stage Deploy Setup (Backend)

This guide walks you through setting up **GitHub Actions** to build, push, and deploy Docker images for the **mow-3-0 backend (stage environment)** using **AWS ECR** and **AWS SSM RunCommand**.

---

## 1️⃣ Repository Setup

### 1.1 Branch rules
- Enable **Require linear history** (no merge commits).
- Protect the `main` branch from direct pushes.
- Leave “Restrict who can push” unchecked (that’s an Enterprise-only feature).

### 1.2 GitHub Environment

In your repo:
> **Settings → Environments → stage**

Add a single **variable**:

| Name             | Value                  | Type     | Notes                                     |
|------------------|------------------------|----------|-------------------------------------------|
| `AWS_ACCOUNT_ID` | `<your_aws_account_id` | Variable | AWS account IDs aren’t considered secrets |

You don’t need signed commits or required reviewers.

---

## 2️⃣ AWS Setup

### 2.1 Environment variables

Run these once from your local machine (macOS example):

```bash
PROFILE=admin-cli-sso
REGION=us-east-1
ENV=stage
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text --profile "$PROFILE")
```

### 2.2 Create ECR repositories

```bash
PROJECT_TAGS=(
  "Key=mow:project,Value=mow-3-0"
  "Key=mow:component,Value=backend"
  "Key=mow:environment,Value=${ENV}"
  "Key=mow:owner,Value=james"
  "Key=mow:managed-by,Value=gh-actions"
  "Key=mow:cost-center,Value=ops-aws-ec2"
  "Key=mow:repo,Value=github.com/your-org/mow-backend"
)

REPOS=(django supercronic mkdocs caddy postgres otelcol prometheus loki tempo grafana postgres-exporter)

for repo in "${REPOS[@]}"; do
  aws ecr create-repository \
    --repository-name "mow-3-0/backend/${ENV}/${repo}" \
    --image-scanning-configuration scanOnPush=true \
    --image-tag-mutability MUTABLE \
    --region "$REGION" \
    --profile "$PROFILE" >/dev/null 2>&1 || true

  TAGS=(
    "${PROJECT_TAGS[@]}"
    "Key=Name,Value=mow-3-0-backend-ecr-${ENV}-${repo}"
    "Key=mow:service,Value=${repo}"
  )

  aws ecr tag-resource \
    --resource-arn "arn:aws:ecr:${REGION}:${ACCOUNT_ID}:repository/mow-3-0/backend/${ENV}/${repo}" \
    --tags "${TAGS[@]}" \
    --region "$REGION" \
    --profile "$PROFILE"
done
```

---

### 2.3 Configure GitHub OIDC trust (once per AWS account)

Get the GitHub Actions thumbprint:

```bash
echo | \
openssl s_client -servername token.actions.githubusercontent.com \
  -connect token.actions.githubusercontent.com:443 2>/dev/null \
| openssl x509 -fingerprint -noout -sha1
```

Then create the OIDC provider:

```bash
THUMBPRINT=$(echo | openssl s_client -servername token.actions.githubusercontent.com \
  -connect token.actions.githubusercontent.com:443 2>/dev/null \
  | openssl x509 -fingerprint -noout -sha1 \
  | awk -F= '{print tolower($2)}' \
  | tr -d :)
  
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com \
  --thumbprint-list "$THUMBPRINT" \
  --profile "$PROFILE"
```

---

### 2.4 Create the GitHub Actions deploy role

#### Trust policy (`/tmp/gh-oidc-trust.json`)

Replace your org/repo and environment:

```bash
cat <<'EOF' > /tmp/gh-oidc-trust.json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Federated": "arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com" },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
          "token.actions.githubusercontent.com:sub": "repo:your-org/mow-backend:environment:stage"
        }
      }
    }
  ]
}
EOF
```

Then replace ACCOUNT_ID:

> ```bash
> sed -i '' "s/ACCOUNT_ID/$ACCOUNT_ID/g" /tmp/gh-oidc-trust.json
> ```

Create the role:

```bash
aws iam create-role \
  --role-name mow-3-0-backend-deploy-stage-gha-deployer \
  --assume-role-policy-document file:///tmp/gh-oidc-trust.json \
  --profile "$PROFILE"
```

---

#### Permissions policy (`/tmp/gh-deploy-policy.json`)

```bash
cat <<'EOF' > /tmp/gh-deploy-policy.json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "EcrPushPull",
      "Effect": "Allow",
      "Action": [
        "ecr:GetAuthorizationToken",
        "ecr:BatchCheckLayerAvailability",
        "ecr:CompleteLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:InitiateLayerUpload",
        "ecr:PutImage",
        "ecr:BatchGetImage",
        "ecr:GetDownloadUrlForLayer",
        "ecr:DescribeRepositories",
        "ecr:ListImages",
        "ecr:DescribeImages"
      ],
      "Resource": "*"
    },
    {
      "Sid": "SendCommandDocument",
      "Effect": "Allow",
      "Action": "ssm:SendCommand",
      "Resource": [
        "arn:aws:ssm:${REGION}::document/AWS-RunShellScript",
        "arn:aws:ssm:${REGION}:${ACCOUNT_ID}:document/*"
      ]
    },
    {
      "Sid": "SendCommandToTaggedInstances",
      "Effect": "Allow",
      "Action": "ssm:SendCommand",
      "Resource": "arn:aws:ec2:${REGION}:${ACCOUNT_ID}:instance/*",
      "Condition": {
        "StringEquals": {
          "ssm:resourceTag/mow:component": "backend",
          "ssm:resourceTag/mow:environment": "stage"
        }
      }
    },
    {
      "Sid": "ReadCommandResults",
      "Effect": "Allow",
      "Action": [
        "ssm:GetCommandInvocation",
        "ssm:ListCommands",
        "ssm:ListCommandInvocations"
      ],
      "Resource": "*"
    }
  ]
}
EOF
```

Attach it:

```bash
aws iam put-role-policy \
  --role-name mow-3-0-backend-deploy-stage-gha-deployer \
  --policy-name gha-ecr-ssm-deploy \
  --policy-document file:///tmp/gh-deploy-policy.json \
  --profile "$PROFILE"
```

---

## 3️⃣ EC2 Instance Requirements

Your EC2 instance needs an IAM role that can:

1. **Register and communicate with AWS Systems Manager (SSM)**  
   → via the managed policy: `AmazonSSMManagedInstanceCore`
2. **Pull container images from ECR**  
   → via the managed policy: `AmazonEC2ContainerRegistryReadOnly`

These are AWS-managed policies — no custom JSON needed.

---

### Attach required policies to the instance role

Assuming your EC2 instance profile/role is named:

```
mow-3-0-backend-ec2-stage-ssm-reader
```

(this should have already been done in the manual deployment: [aws_ec2_manual_deploy](aws_ec2_manual_deploy.md)

Run the following commands:

```bash
PROFILE=admin-cli-sso
REGION=us-east-1
INSTANCE_ROLE_NAME=mow-3-0-backend-ec2-stage-ssm-reader

# Attach ECR read-only permissions
aws iam attach-role-policy \
  --role-name "$INSTANCE_ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly \
  --profile "$PROFILE"

# Attach SSM core permissions
aws iam attach-role-policy \
  --role-name "$INSTANCE_ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore \
  --profile "$PROFILE"
```

Verify that both are attached:

```bash
aws iam list-attached-role-policies \
  --role-name "$INSTANCE_ROLE_NAME" \
  --profile "$PROFILE"
```

---

### Required EC2 Tags

Your instance **must** be tagged so that the GitHub Actions SSM Run Command can target it automatically:

| Key             | Value   |
| --------------- | ------- |
| mow:component   | backend |
| mow:environment | stage   |

Check your tags:

```bash
aws ec2 describe-tags \
  --filters "Name=resource-type,Values=instance" \
  "Name=resource-id,Values=<your-instance-id>" \
  --profile "$PROFILE"
```

These tags allow the SSM Run Command in your GitHub workflow to automatically select this instance for deploys.

---

## 4️⃣ Docker Compose Deploy File

`docker-compose.deploy.yml` (on the EC2 box):

```yaml
services:
  django:
    image: ${ECR_URI}/mow-3-0/backend/stage/django:stage
  supercronic:
    image: ${ECR_URI}/mow-3-0/backend/stage/supercronic:stage
  mkdocs:
    image: ${ECR_URI}/mow-3-0/backend/stage/mkdocs:stage
  caddy:
    image: ${ECR_URI}/mow-3-0/backend/stage/caddy:stage
  postgres:
    image: ${ECR_URI}/mow-3-0/backend/stage/postgres:stage
  otelcol:
    image: ${ECR_URI}/mow-3-0/backend/stage/otelcol:stage
  prometheus:
    image: ${ECR_URI}/mow-3-0/backend/stage/prometheus:stage
  loki:
    image: ${ECR_URI}/mow-3-0/backend/stage/loki:stage
  tempo:
    image: ${ECR_URI}/mow-3-0/backend/stage/tempo:stage
  grafana:
    image: ${ECR_URI}/mow-3-0/backend/stage/grafana:stage
  postgres-exporter:
    image: ${ECR_URI}/mow-3-0/backend/stage/postgres-exporter:stage
```

This keeps deploys “image-only” (no repo checkout on the box) while the **base** compose retains volumes/networks.

---

## 5️⃣ GitHub Actions Workflow

The entire automation is committed as:

```
.github/workflows/deploy-stage.yml
```

It:

* Builds **multi-arch** (amd64 + arm64) Docker images for **django**, **supercronic**, **mkdocs**, and the baked-config infra images (**caddy**, **postgres**, **otelcol**, **prometheus**, **loki**, **tempo**, **grafana**, **postgres-exporter**).
* Pushes each to ECR under `:SHA` and `:stage` tags.
* Bundles the Compose files as a **workflow artifact** that the instance downloads via SSM (using the built-in `GITHUB_TOKEN`).
* Uses OIDC to assume the deploy role.
* Runs an **SSM Run Command** that:

  * Refreshes `.env` from SSM
  * Downloads and extracts the compose bundle
  * Logs into ECR and pulls updated images
  * Runs migrations + collectstatic
  * Restarts containers

You can view or edit this file in-repo as needed.

---

## 6️⃣ Verifying Deployments

### 6.1 Confirm SSM Command ran

To see the last SSM command and its result:

```bash
aws ssm list-commands --region us-east-1 --max-items 5
aws ssm list-command-invocations --command-id <command-id> --details
```

### 6.2 SSH in and inspect logs

```bash
# View the agent log
sudo tail -n 100 /var/log/amazon/ssm/amazon-ssm-agent.log

# View the command’s stdout/stderr
cd /var/lib/amazon/ssm/<instance-id>/
sudo find . -name stdout -o -name stderr | tail
sudo less <path-to>/stdout
sudo less <path-to>/stderr
```

### 6.3 Check Docker container activity

```bash
# 1) See container start times (sort newest first)
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}' --no-trunc | sort -rk3

# 2) Exact start timestamps
docker inspect -f '{{.Name}} -> {{.State.StartedAt}}' $(docker ps -q) | sort
```

If containers show new start times and the images match `:stage`, your deploy succeeded.

---

## 7️⃣ Rollbacks

Since the workflow tags both `:SHA` and `:stage`, rollbacks are easy:

```bash
aws ecr batch-get-image \
  --repository-name mow-3-0/backend/stage/django \
  --image-ids imageTag=<previous-sha> \
  --query 'images[0].imageId.imageDigest' --output text
# then retag as stage using aws ecr put-image
```

---

✅ **You’re done!**
Merging to `main` now builds, pushes, and deploys all backend images (including infra) to your **stage** EC2 automatically, without checking out the repo on the instance.
