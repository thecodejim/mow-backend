# AWS EC2 Manual Deployment

This guide walks through a **manual deployment of the mow-3-0 backend** onto an AWS EC2 instance using Docker Compose and configuration pulled from SSM Parameter Store.  
It builds on earlier phases where you created your AWS account, IAM Identity Center, and tagging and SSM parameter conventions.

---

## Overview

This phase covers:

1. Prerequisites
2. Create the EC2 Role and Policy
3. Tagging Roles and Instance Profiles  
4. Create the Security Group
5. Create the Key Pair (for SSH)
6. Allocate and Tag the Elastic IP
7. (Optional but Recommended) Add DNS A Records
8. Make the Bootstrap Bundle and Upload to S3
9. Build and Push Images to ECR
10. Prepare and Launch the EC2 Instance
11. Verify Connectivity
12. Confirm the Role and Policy Access
13. (Optional) Make It Resilient at Boot (systemd)
14. Sanity Tests and Troubleshooting
15. Using Session Manager (Optional)

---

## 1. Prerequisites

You should already have:

- A working **AWS CLI profile**, e.g. `admin-cli-sso`
- Your **SSM Parameter Store** set up with application secrets and configuration under paths like:


```
/mow_3_0/backend/django/stage/...
/mow_3_0/backend/postgres/stage/...
```


- A working tagging plan
- Docker images and compose files in your repo:
- `docker-compose.base.yml`
- `docker-compose.prod.yml`


---

## 2. Create the EC2 Role and Instance Profile

This instance role allows the EC2 instance to read configuration and secrets from SSM for the `stage` environment only.


```bash
aws iam create-role \
--role-name mow-3-0-backend-ec2-stage-ssm-reader \
--assume-role-policy-document '{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "Service": "ec2.amazonaws.com" },
      "Action": "sts:AssumeRole"
    }
  ]
}' \
--profile admin-cli-sso
```


### Attach Policy (Stage-Only SSM Read + EC2 Describe)

Attach a single inline policy combining both SSM stage-only read access and EC2 describe permissions to the `mow-3-0-backend-ec2-stage-ssm-reader` role.

AllowListByPathForProject, AllowStageRead, DenyNonStageSingleGets and DecryptViaSSMOnly are needed to read ssm params (env vars).

AllowEC2Describe is needed in user-data.sh to format the postgres-data volume.


```bash
aws iam put-role-policy \
  --role-name mow-3-0-backend-ec2-stage-ssm-reader \
  --policy-name mow-3-0-backend-ec2-stage-ssm-read-and-ec2-describe \
  --policy-document '{
        "Version": "2012-10-17",
        "Statement": [
            {
                "Sid": "AllowListByPathForProject",
                "Effect": "Allow",
                "Action": "ssm:GetParametersByPath",
                "Resource": [
                    "arn:aws:ssm:us-east-1:*:parameter/mow_3_0/backend",
                    "arn:aws:ssm:us-east-1:*:parameter/mow_3_0/backend/*"
                ]
            },
            {
                "Sid": "AllowStageRead",
                "Effect": "Allow",
                "Action": [
                    "ssm:GetParameter",
                    "ssm:GetParameters"
                ],
                "Resource": "arn:aws:ssm:us-east-1:*:parameter/mow_3_0/backend/*/stage/*"
            },
            {
                "Sid": "DenyNonStageSingleGets",
                "Effect": "Deny",
                "Action": [
                    "ssm:GetParameter",
                    "ssm:GetParameters"
                ],
                "NotResource": "arn:aws:ssm:us-east-1:*:parameter/mow_3_0/backend/*/stage/*"
            },
            {
                "Sid": "DecryptViaSSMOnly",
                "Effect": "Allow",
                "Action": "kms:Decrypt",
                "Resource": "*",
                "Condition": {
                    "StringEquals": {
                        "kms:ViaService": "ssm.us-east-1.amazonaws.com"
                    }
                }
            },
            {
                "Sid": "AllowEC2Describe",
                "Effect": "Allow",
                "Action": [
                    "ec2:DescribeVolumes",
                    "ec2:DescribeInstances"
                ],
                "Resource": "*"
            }
        ]
    }' \
  --profile admin-cli-sso
```


### Create Instance Profile and attach role


```bash
aws iam create-instance-profile \
  --instance-profile-name mow-3-0-backend-ec2-stage-ssm-reader-profile \
  --profile admin-cli-sso

aws iam add-role-to-instance-profile \
  --instance-profile-name mow-3-0-backend-ec2-stage-ssm-reader-profile \
  --role-name mow-3-0-backend-ec2-stage-ssm-reader \
  --profile admin-cli-sso
```


---

## 3. Tagging the Role and Instance Profile

You can tag both the IAM role and instance profile for cost and ownership tracking:


```bash
aws iam tag-role \
  --role-name mow-3-0-backend-ec2-stage-ssm-reader \
  --tags \
    Key=mow:project,Value=mow-3-0 \
    Key=mow:component,Value=backend \
    Key=mow:environment,Value=stage \
    Key=mow:owner,Value=james \
    Key=mow:managed-by,Value=manual \
  --profile admin-cli-sso
```


```bash
aws iam tag-instance-profile \
  --instance-profile-name mow-3-0-backend-ec2-stage-ssm-reader-profile \
  --tags \
    Key=mow:project,Value=mow-3-0 \
    Key=mow:component,Value=backend \
    Key=mow:environment,Value=stage \
    Key=mow:owner,Value=james \
    Key=mow:managed-by,Value=manual \
  --profile admin-cli-sso
```


---

## 4. Create the Security Group

Caddy and Let’s Encrypt require both HTTP (80) and HTTPS (443) for ACME validation.


```bash
aws ec2 create-security-group \
  --group-name mow-3-0-backend-ec2-stage-web-sg \
  --description "Web access for mow-3-0 backend stage" \
  --vpc-id vpc-xxxxxxxxxxxxxxxxx \
  --profile admin-cli-sso
```


### Allow Web Traffic


```bash
aws ec2 authorize-security-group-ingress \
  --group-name mow-3-0-backend-ec2-stage-web-sg \
  --protocol tcp --port 80 --cidr 0.0.0.0/0 \
  --profile admin-cli-sso

aws ec2 authorize-security-group-ingress \
  --group-name mow-3-0-backend-ec2-stage-web-sg \
  --protocol tcp --port 443 --cidr 0.0.0.0/0 \
  --profile admin-cli-sso
```


### Allow SSH From Your IP


```bash
aws ec2 authorize-security-group-ingress \
  --group-name mow-3-0-backend-ec2-stage-web-sg \
  --protocol tcp --port 22 --cidr <your.ip.address>/32 \
  --profile admin-cli-sso
```


> 💡 Tip: Use `curl ifconfig.me` to check your current public IP before connecting.

---

## 5. Create the Key Pair (SSH Access)


```bash
aws ec2 create-key-pair \
  --key-name mow-3-0-backend-ec2-stage-key \
  --query 'KeyMaterial' \
  --output text > mow-3-0-backend-ec2-stage-key.pem
chmod 400 mow-3-0-backend-ec2-stage-key.pem
```


---

## 6. Allocate and Tag the Elastic IP


```bash
aws ec2 allocate-address \
  --domain vpc \
  --profile admin-cli-sso
```


Tag the Elastic IP:


```bash
aws ec2 create-tags \
  --resources <allocation-id> \
  --tags \
    Key=Name,Value=mow-3-0-backend-ec2-stage-eip \         
    Key=mow:project,Value=mow-3-0 \
    Key=mow:component,Value=backend \
    Key=mow:owner,Value=james \
    Key=mow:managed-by,Value=manual \
    Key=mow:cost-center,Value=ops-aws-ec2 \
    Key=mow:repo,Value=github.com/your-org/mow-backend \
    Key=mow:environment,Value=stage \
  --profile admin-cli-sso
```


---

## 7. (Optional but Recommended) Add DNS A Records

Once you have the Elastic IP, create A records for your domain before deploying to avoid Let's Encrypt rate limits.

---

## 8. Make the Bootstrap Bundle and Upload to S3

### Create the Bootstrap Zip

Run from the repo root (puts files at the zip root):


```bash
zip -j compose-bundle.zip \
  docker-compose.base.yml \
  docker-compose.prod.yml \
  docker-compose.deploy.yml \
  aws/scripts/ssm-to-env.sh
```


### Create & Tag the S3 Bucket, Upload the Bundle


```bash
REGION="us-east-1"
BUCKET="mow-bootstrap-artifacts-${REGION}"
PROJECT_PATH="mow-3-0/backend/stage"
PROFILE="admin-cli-sso"

# Create bucket (special case: us-east-1 has no LocationConstraint)
aws s3api create-bucket \
  --bucket "$BUCKET" \
  --region "$REGION" \
  --profile "$PROFILE" || true

# Tag bucket
aws s3api put-bucket-tagging \
  --bucket "$BUCKET" \
  --tagging '{
    "TagSet": [
      {"Key": "Name", "Value": "mow-3-0-backend-stage-bootstrap"},
      {"Key": "mow:project", "Value": "mow-3-0"},
      {"Key": "mow:component", "Value": "backend"},
      {"Key": "mow:environment", "Value": "stage"},
      {"Key": "mow:owner", "Value": "james"},
      {"Key": "mow:managed-by", "Value": "manual"},
      {"Key": "mow:cost-center", "Value": "ops-aws-s3"},
      {"Key": "mow:repo", "Value": "github.com/your-org/mow-backend"},
      {"Key": "mow:version", "Value": "backend@2025.10.0"}
    ]
  }' \
  --profile "$PROFILE"

# Upload bundle
aws s3 cp compose-bundle.zip \
  "s3://${BUCKET}/${PROJECT_PATH}/compose-bundle.zip" \
  --region "$REGION" \
  --profile "$PROFILE" \
  --sse AES256
```


### Give the EC2 Instance Role Read Access to the S3 Bundle


```bash
INSTANCE_ROLE_NAME=mow-3-0-backend-ec2-stage-ssm-reader
BUCKET=mow-bootstrap-artifacts-us-east-1
PREFIX=mow-3-0/backend/stage/

cat > /tmp/s3-read-bootstrap.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "ListBucketPrefix",
      "Effect": "Allow",
      "Action": [ "s3:ListBucket" ],
      "Resource": "arn:aws:s3:::${BUCKET}",
      "Condition": { "StringLike": { "s3:prefix": [ "${PREFIX}*" ] } }
    },
    {
      "Sid": "GetObjectsUnderPrefix",
      "Effect": "Allow",
      "Action": [ "s3:GetObject" ],
      "Resource": "arn:aws:s3:::${BUCKET}/${PREFIX}*"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name "$INSTANCE_ROLE_NAME" \
  --policy-name s3-read-bootstrap \
  --policy-document file:///tmp/s3-read-bootstrap.json
```


---

## 9. **Build and Push Images to ECR**

Before launching your new instance, you must ensure your latest Docker images are built and pushed to AWS ECR.
These will be the same images your EC2 instance will pull on startup.

### Build and Push Script

From your repo root, run:


```bash
chmod +x aws/scripts/build-and-push-ecr.sh
```

Then build and push all backend images:

```bash
./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso
```


This will:

* Build multi-arch images (`linux/amd64,linux/arm64`)
* Push them to ECR under both `:<SHA>` and `:stage` tags
* Automatically create any missing ECR repositories under:

```
<account>.dkr.ecr.us-east-1.amazonaws.com/mow-3-0/backend/stage/<image>
```

### Useful Options

* Build only selected images:


```bash
./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --images django,caddy
```


* Dry run (no push):


```bash
./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --dry-run
```


* Skip updating the moving `:stage` tag:


```bash
./aws/scripts/build-and-push-ecr.sh --profile admin-cli-sso --no-stage
```


Once this completes successfully, your EC2 instance can pull images tagged as `:stage` during deployment.

---

## 10. Prepare and Launch the EC2 Instance

### Get the Latest Ubuntu 24.04 ARM64 AMI


```bash
aws ssm get-parameters \
  --names /aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id \
  --region us-east-1 \
  --query "Parameters[0].Value" \
  --output text \
  --profile admin-cli-sso
```


### Create the Instance

This guide assumes you are in the root dir of the backend project, such that this filepath is correct:

`--user-data file://aws/scripts/user-data.sh`


```bash
aws ec2 run-instances \
  --image-id <latest-ami-id> \
  --instance-type t4g.medium \
  --key-name mow-3-0-backend-ec2-stage-key \
  --iam-instance-profile Name=mow-3-0-backend-ec2-stage-ssm-reader-profile \
  --security-group-ids <sg-id> \
  --block-device-mappings '[
    {
      "DeviceName":"/dev/sda1",
      "Ebs":{"VolumeSize":20,"VolumeType":"gp3","DeleteOnTermination":true}
    }
  ]' \
  --user-data file://aws/scripts/user-data.sh \
  --tag-specifications '[
    {
      "ResourceType":"instance",
      "Tags":[
        {"Key":"Name","Value":"mow-3-0-backend-ec2-stage"},
        {"Key":"mow:project","Value":"mow-3-0"},
        {"Key":"mow:component","Value":"backend"},
        {"Key":"mow:owner","Value":"james"},
        {"Key":"mow:managed-by","Value":"manual"},
        {"Key":"mow:cost-center","Value":"ops-aws-ec2"},
        {"Key":"mow:repo","Value":"github.com/your-org/mow-backend"},
        {"Key":"mow:environment","Value":"stage"}
      ]
    },
    {
      "ResourceType":"volume",
      "Tags":[
        {"Key":"Name","Value":"mow-3-0-backend-ec2-stage-root"},
        {"Key":"mow:project","Value":"mow-3-0"},
        {"Key":"mow:component","Value":"backend"},
        {"Key":"mow:owner","Value":"james"},
        {"Key":"mow:managed-by","Value":"manual"},
        {"Key":"mow:cost-center","Value":"ops-aws-ec2"},
        {"Key":"mow:repo","Value":"github.com/your-org/mow-backend"},
        {"Key":"mow:environment","Value":"stage"}
      ]
    }
  ]' \
  --count 1 \
  --region us-east-1 \
  --profile admin-cli-sso
```


Then associate the Elastic IP:


```bash
aws ec2 associate-address \
  --instance-id <instance-id> \
  --allocation-id <alloc-id> \
  --profile admin-cli-sso
```


If you need the public IP or other info for an Elastic IP you can call this:


```bash
aws ec2 describe-addresses --region us-east-1 --profile admin-cli-sso
``` 


or by tag


```bash
aws ec2 describe-addresses \
  --filters "Name=tag:Name,Values=mow-3-0-backend-ec2-stage-eip" \
  --query 'Addresses[*].PublicIp' \
  --output text \
  --region us-east-1 \
  --profile admin-cli-sso
```


---

## 11. Verify Connectivity

* **SSH access:**


```bash
ssh -i mow-3-0-backend-ec2-stage-key.pem ubuntu@<EIP>
```


* **HTTPS access:**
  Visit `https://<your-domain>` or `https://<EIP>` to verify that Caddy serves your app.

---

## 12. Confirm Role and Policy Access

Use the IAM policy simulator to confirm the instance role has access only to stage:

First get your acccount id:


```bash
aws sts get-caller-identity --query Account --output text --profile admin-cli-sso    
```


then


```bash
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::<account-id>:role/mow-3-0-backend-ec2-stage-ssm-reader \
  --action-names ssm:GetParameter \
  --resource-arns arn:aws:ssm:us-east-1:<account-id>:parameter/mow_3_0/backend/django/stage/SECRET_KEY \
  --profile admin-cli-sso
```


Result should show `Decision: allowed`.

---

## 13. Sanity Tests and Troubleshooting

* **SSH Connection** – If it times out, confirm your IP hasn’t changed and matches your SG rule.
* **Logs** – Check with `sudo journalctl -u cloud-init` and `docker compose logs -f`.
* **Caddy/HTTPS** – Ensure ports 80 and 443 are open and DNS A records exist.

---

## 14. (Optional) Make It Resilient at Boot

You can ensure Docker Compose starts automatically after reboot by creating a systemd service file:

`/etc/systemd/system/mow.service`


```ini
[Unit]
Description=Mow Backend Compose Stack
After=network.target docker.service
Requires=docker.service

[Service]
WorkingDirectory=/opt/app
ExecStart=/usr/bin/docker compose -f docker-compose.base.yml -f docker-compose.prod.yml up -d
ExecStop=/usr/bin/docker compose -f docker-compose.base.yml -f docker-compose.prod.yml down
Restart=always
User=ubuntu

[Install]
WantedBy=multi-user.target
```


Then enable it:


```bash
sudo systemctl enable mow.service
sudo systemctl start mow.service
```


---

## 15. (Optional) Using Session Manager

For environments without SSH or key pairs, you can connect via SSM Session Manager:


```bash
aws ssm start-session --target <instance-id> --profile admin-cli-sso
```


This works automatically if the SSM agent and IAM permissions are configured correctly.

You will need to attach Session Manager access to the role you created earlier: `mow-ec2-ssm-reader`


```bash
aws iam attach-role-policy \
  --role-name mow-3-0-backend-ec2-stage-ssm-reader \
  --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore \
  --profile admin-cli-sso
```


* **SSM Access** – If you see access denied, verify the policy is correct.
