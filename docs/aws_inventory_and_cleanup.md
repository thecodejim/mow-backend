# AWS Inventory and Cleanup Toolkit

This guide walks through using a set of Bash scripts to **inventory**, **analyze**, and **safely clean up** AWS resources across all regions.
These scripts help you identify legacy resources, reduce costs, and prepare for future infrastructure automation.

---

## 🧩 Prerequisites

Before using these scripts:

1. **Install and configure AWS CLI with SSO:**

   ```bash
   aws configure sso
   ```

   Example profile:

   ```ini
   [profile admin-cli-sso]
   sso_session = james-mbp-cli
   sso_account_id = <your-account-id>
   sso_role_name = AdministratorAccess
   region = us-east-1
   ```

2. **Login with SSO:**

   ```bash
   aws sso login --profile admin-cli-sso
   ```

3. **Install jq** (for JSON parsing):

   ```bash
   brew install jq     # macOS
   sudo apt install jq # Ubuntu/Debian
   ```

4. **Make all scripts executable:**

   ```bash
   chmod +x *.sh
   ```

---

## 🗂️ Script Groups

Scripts are grouped into three main categories:

* **Inventory:** Gather data about resources.
* **Analysis / Reporting:** Identify unused or orphaned items.
* **Cleanup / Deletion:** Remove unwanted resources in a safe order.

---

## 🧭 Inventory Scripts

### `get-organizations-summary.sh`

Summarizes your AWS Organization structure — accounts, roots, and OUs.
Useful for understanding your organization’s layout.

```bash
./get-organizations-summary.sh admin-cli-sso
```

---

### `get-all-tagged-resources.sh`

Lists **all AWS resources** across all regions using the Resource Tagging API.
Outputs a unified JSONL file for global inventory.

```bash
./get-all-tagged-resources.sh admin-cli-sso
```

Output: `all-tagged-resources.jsonl`

---

### `get-ec2-instances.sh`

Lists all EC2 instances (running or stopped) in every region.

```bash
./get-ec2-instances.sh admin-cli-sso
```

Output: `ec2-instances.jsonl`

---

### `get-ec2-network-details.sh`

Inventories all EC2 networking components:
VPCs, Subnets, Route Tables, IGWs, Security Groups, and NACLs.

```bash
./get-ec2-network-details.sh admin-cli-sso
```

Outputs:
`vpcs.jsonl`, `internet-gateways.jsonl`, `route-tables.jsonl`, etc.

---

### `get-vpc-inventory.sh`

Collects all VPC-related information in one sweep per region.

```bash
./get-vpc-inventory.sh admin-cli-sso
```

Useful for confirming regional VPC structures.

---

### `get-s3-buckets.sh`

Lists all S3 buckets globally and their regions.

```bash
./get-s3-buckets.sh admin-cli-sso
```

Output: `s3-buckets.jsonl`

---

### `get-rds-inventory.sh`

Inventories all RDS databases and snapshots.

```bash
./get-rds-inventory.sh admin-cli-sso
```

---

### `get-ebs-volumes-all.sh`

Lists all EBS volumes and shows if they’re attached or orphaned.

```bash
./get-ebs-volumes-all.sh admin-cli-sso
```

---

### `get-ebs-snapshots.sh`

Lists all EBS snapshots owned by your account.

```bash
./get-ebs-snapshots.sh admin-cli-sso
```

---

### `get-owned-amis.sh`

Lists all AMIs you own (to catch legacy images).

```bash
./get-owned-amis.sh admin-cli-sso
```

---

### `get-cloudformation-stacks.sh`

Lists all CloudFormation stacks, even deleted or failed ones, across all regions.

```bash
./get-cloudformation-stacks.sh admin-cli-sso
```

Useful for understanding what provisioned older resources.

---

### `get-elb-inventory.sh`

Inventories Classic ELBs and ALB/NLB load balancers.

```bash
./get-elb-inventory.sh admin-cli-sso
```

---

### `get-autoscaling.sh`

Lists all Auto Scaling Groups (ASGs) and launch configurations.

```bash
./get-autoscaling.sh admin-cli-sso
```

---

### `get-lambda-and-logs.sh`

Inventories AWS Lambda functions and related CloudWatch log groups.

```bash
./get-lambda-and-logs.sh admin-cli-sso
```

---

### `get-iam-global.sh`

Lists IAM users, roles, groups, policies, and MFA devices (global scope).

```bash
./get-iam-global.sh admin-cli-sso
```

---

## 🔎 Analysis / Reporting Scripts

### `get-unattached-ebs.sh`

Finds detached EBS volumes that are safe to delete.

```bash
./get-unattached-ebs.sh admin-cli-sso
```

---

### `get-unused-sgs.sh` and `get-unused-security-groups.sh`

Identifies security groups not attached to instances or ENIs.

```bash
./get-unused-sgs.sh admin-cli-sso
```

or

```bash
./get-unused-security-groups.sh admin-cli-sso
```

Output: `unused-security-groups.txt`

---

### `get-unassociated-eips.sh`

Lists Elastic IPs that are allocated but not associated with any resource.

```bash
./get-unassociated-eips.sh admin-cli-sso
```

---

### `retention-or-delete-log-groups.sh`

Lists CloudWatch log groups with creation dates and retention periods, helping you decide which to delete.

```bash
./retention-or-delete-log-groups.sh admin-cli-sso
```

---

### `vpc-blockers.sh`

Shows dependencies attached to a specific VPC before deletion.

```bash
./vpc-blockers.sh admin-cli-sso us-east-2 vpc-0123abcd4567efgh8
```

---

## 🧹 Cleanup / Deletion Scripts

> ⚠️ **Safety first:**
> All deletion scripts default to `DRY_RUN=1`.
> To perform real deletions, set `DRY_RUN=0` explicitly.

---

### `delete-ec2-instance.sh`

Terminates a single EC2 instance by ID.

```bash
# Preview
./delete-ec2-instance.sh admin-cli-sso i-0123456789abcdef us-east-2

# Actually delete
DRY_RUN=0 ./delete-ec2-instance.sh admin-cli-sso i-0123456789abcdef us-east-2
```

---

### `delete-unattached-ebs.sh`

Deletes detached (unattached) EBS volumes.

```bash
# Preview
./delete-unattached-ebs.sh admin-cli-sso us-east-2

# Delete for real
DRY_RUN=0 ./delete-unattached-ebs.sh admin-cli-sso us-east-2
```

---

### `delete-old-snapshots.sh`

Deletes snapshots older than a given age (e.g., 30 days).

```bash
# Preview
./delete-old-snapshots.sh admin-cli-sso us-east-2 30

# Actually delete
DRY_RUN=0 ./delete-old-snapshots.sh admin-cli-sso us-east-2 30
```

---

### `deregister-old-amis.sh`

Deregisters AMIs older than a specified age (days).

```bash
# Preview
./deregister-old-amis.sh admin-cli-sso us-east-1 90

# Delete
DRY_RUN=0 ./deregister-old-amis.sh admin-cli-sso us-east-1 90
```

---

### `release-unassociated-eips.sh`

Releases all unassociated Elastic IPs.

```bash
# Preview
./release-unassociated-eips.sh admin-cli-sso

# Actually release
DRY_RUN=0 ./release-unassociated-eips.sh admin-cli-sso
```

---

### `delete-detached-igws.sh`

Deletes Internet Gateways that are not attached to any VPC.

```bash
# Preview
./delete-detached-igws.sh admin-cli-sso us-east-1

# Delete
DRY_RUN=0 ./delete-detached-igws.sh admin-cli-sso us-east-1
```

---

### `delete-unused-sgs.sh`

Deletes unused security groups (based on analysis output).

```bash
# Preview
./delete-unused-sgs.sh admin-cli-sso us-east-1

# Delete
DRY_RUN=0 ./delete-unused-sgs.sh admin-cli-sso us-east-1
```

---

### `vpc-teardown.sh`

Fully deletes a VPC and all dependencies in correct order.

```bash
# Preview
./vpc-teardown.sh admin-cli-sso us-east-2 vpc-0123abcd4567efgh8

# Delete
DRY_RUN=0 ./vpc-teardown.sh admin-cli-sso us-east-2 vpc-0123abcd4567efgh8
```

> 🧱 **Default VPCs:**
> The script refuses to delete default VPCs unless explicitly allowed:
>
> ```bash
> ALLOW_DEFAULT=1 DRY_RUN=0 ./vpc-teardown.sh admin-cli-sso us-east-2 vpc-xxxx
> ```

---

All these resources —

* **VPC**
* **Subnets**
* **Route Tables**
* **Network ACLs**
* **Security Groups**
* **Internet Gateway**
* **DHCP Options Set**

— are automatically created **by AWS** for every region’s **default VPC**.

---

### 💡 Here’s the pattern

When you open a brand-new AWS account, AWS automatically provisions **one default VPC per region** so you can launch EC2 instances immediately without doing any networking setup.

Each default VPC includes:

| Type                 | Count      | Notes                              |
| -------------------- | ---------- | ---------------------------------- |
| **VPC**              | 1          | CIDR like `172.31.0.0/16`          |
| **Subnets**          | One per AZ | E.g. `172.31.0.0/20` per zone      |
| **Route Tables**     | 1 main     | Routes to IGW                      |
| **Internet Gateway** | 1          | Attached to the VPC                |
| **Network ACL**      | 1          | Default allow all                  |
| **Security Group**   | 1          | “default” group                    |
| **DHCP Options Set** | 1          | `domain-name = amazonaws.com` etc. |

Multiply that across **each region**.

They’re harmless and **free** unless you have something *running inside* them (e.g., EC2, RDS, NAT gateway, EIP, etc.).


* They cost nothing.
* They exist to make “Launch EC2” just work.

---

### 🧹 If you want a minimalist account

You can delete them safely using:

```bash
ALLOW_DEFAULT=1 DRY_RUN=0 ./vpc-teardown.sh admin-cli-sso <region> vpc-xxxx
```

…for each region where you want to remove the default VPC.

Or simply leave them — they’re perfectly fine to ignore.


---

## ✅ Suggested Workflow

1. **Inventory (what do I have?)**

   ```bash
   ./get-all-tagged-resources.sh admin-cli-sso
   ./get-ec2-instances.sh admin-cli-sso
   ./get-ec2-network-details.sh admin-cli-sso
   ./get-ebs-volumes-all.sh admin-cli-sso
   ./get-s3-buckets.sh admin-cli-sso
   ./get-rds-inventory.sh admin-cli-sso
   ./get-elb-inventory.sh admin-cli-sso
   ```

2. **Analyze (what’s unused?)**

   ```bash
   ./get-unattached-ebs.sh admin-cli-sso
   ./get-unused-sgs.sh admin-cli-sso
   ./get-unassociated-eips.sh admin-cli-sso
   ./vpc-blockers.sh admin-cli-sso us-east-2 vpc-xxxx
   ```

3. **Clean up (what can I safely remove?)**

   ```bash
   DRY_RUN=0 ./delete-unattached-ebs.sh admin-cli-sso us-east-2
   DRY_RUN=0 ./delete-unused-sgs.sh admin-cli-sso us-east-2
   DRY_RUN=0 ./release-unassociated-eips.sh admin-cli-sso
   DRY_RUN=0 ./delete-old-snapshots.sh admin-cli-sso us-east-2 30
   DRY_RUN=0 ./deregister-old-amis.sh admin-cli-sso us-east-2 90
   ```

4. **Teardown (deep cleanup if desired)**

   ```bash
   ./vpc-blockers.sh admin-cli-sso us-east-2 vpc-xxxx
   DRY_RUN=0 ./vpc-teardown.sh admin-cli-sso us-east-2 vpc-xxxx
   ```

5. **Verify**

   ```bash
   ./get-all-tagged-resources.sh admin-cli-sso
   ```

---

## 🧠 Best Practices

* Always run in **dry run** first (`DRY_RUN=1`, default).
* Delete EC2 instances **before** cleaning up networks or volumes.
* Avoid deleting **default VPCs** unless you intentionally want a minimal account.
* Re-authenticate (`aws sso login`) if commands start failing unexpectedly.
* Keep your cleanup scripts under version control for reproducibility.

---