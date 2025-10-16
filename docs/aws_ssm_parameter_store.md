# AWS: Systems Manager Parameter Store

## Overview

AWS **Systems Manager Parameter Store (SSM)** provides a central, secure, and versioned way to store **configuration variables** and **secrets** for your applications.

Benefits:

* Centralized configuration across environments
* Native encryption for secrets using AWS KMS
* Easy integration with EC2, ECS, Lambda, and CI/CD
* Supports tagging, versioning, and auditing

We use Parameter Store to replace hard-coded `.env` values in production deployments, allowing us to manage secrets safely and uniformly.

---

## Parameter Types

| Type           | Encrypted | Typical Use                         |
| -------------- | --------- | ----------------------------------- |
| `String`       | ❌         | Non-secret values (DB name, region) |
| `SecureString` | ✅ (KMS)   | Secrets (passwords, keys, tokens)   |

---

## Naming Convention

Parameters are stored in a **hierarchical path** format:

```
/<project>/<component>/<service>/<environment>/<KEY>
```

Example:

```
/mow_3_0/backend/postgres/stage/POSTGRES_DB
/mow_3_0/backend/django/prod/SECRET_KEY
```

* Use lowercase project names with underscores.
* Separate logical layers clearly (project → component → service → environment → key).
* Secrets always use `SecureString` type.

---

## Setup Prerequisites

You’ll need:

* **AWS CLI v2**
* **jq** (for JSON handling)
* Logged in via SSO:

  ```bash
  aws sso login --profile admin-cli-sso
  ```

Recommended directory layout:

```
aws/
  scripts/
    ssm-put-param.sh
    ssm-put-secure-param.sh
    ssm-put-and-tag.sh
    ssm-put-secure-and-tag.sh
    ssm-list-param-keys.sh
    ssm-seed-from-env.sh
    ssm-export-env.sh
    ssm-apply-tags.sh
    ssm-delete-param.sh
    ssm-delete-by-path.sh
  tags/
    backend/
      base.json
      postgres.json
      stage.json
```

Make scripts executable after cloning:

```bash
chmod +x aws/scripts/ssm-*.sh
```

---

## 1. Create or Update Parameters

### a) Plain-Text Parameter (`String`)

**Script:** `ssm-put-param.sh`

```bash
# Dry run (default)
./aws/scripts/ssm-put-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_DB ok_db

# Apply for real
DRY_RUN=0 ./aws/scripts/ssm-put-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_DB ok_db
```

This creates or updates the parameter using the **String** type.

---

### b) Encrypted Parameter (`SecureString`)

**Script:** `ssm-put-secure-param.sh`

```bash
# Dry run
./aws/scripts/ssm-put-secure-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/django/stage/SECRET_KEY REDACTED

# Apply with default KMS key (alias/aws/ssm)
DRY_RUN=0 ./aws/scripts/ssm-put-secure-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/django/stage/SECRET_KEY "super-secret"

# Apply with custom KMS key
DRY_RUN=0 ./aws/scripts/ssm-put-secure-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/django/stage/SECRET_KEY "super-secret" \
  --key-id alias/myapp/ssm
```

---

## 2. Create and Tag in One Step

We generally tag parameters immediately so they’re visible in billing and search.

### a) Plain Text + Tagging

**Script:** `ssm-put-and-tag.sh`

```bash
# Dry run
./aws/scripts/ssm-put-and-tag.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_USER mow \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/stage.json \
  --name "mow-3-0-backend-postgres-stage" \
  --print-keys

# Apply (set DRY_RUN=0)
DRY_RUN=0 ./aws/scripts/ssm-put-and-tag.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_USER mow \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/stage.json \
  --name "mow-3-0-backend-postgres-stage" \
  --print-keys
```

---

### b) Secure + Tagging

**Script:** `ssm-put-secure-and-tag.sh`

```bash
# Dry run
./aws/scripts/ssm-put-secure-and-tag.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_PASSWORD REDACTED \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/stage.json \
  --name "mow-3-0-backend-postgres-stage" \
  --print-keys

# Apply (custom key)
DRY_RUN=0 ./aws/scripts/ssm-put-secure-and-tag.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_PASSWORD "s3cr3t!" \
  --key-id alias/myapp/ssm \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/stage.json \
  --name "mow-3-0-backend-postgres-stage" \
  --print-keys
```

---

## 3. List Parameters

**Script:** `ssm-list-param-keys.sh`

List parameters by prefix or substring:

```bash
# All parameters
./aws/scripts/ssm-list-param-keys.sh admin-cli-sso us-east-1

# Filter by prefix
./aws/scripts/ssm-list-param-keys.sh admin-cli-sso us-east-1 \
  --prefix /mow_3_0/backend/

# Filter by substring
./aws/scripts/ssm-list-param-keys.sh admin-cli-sso us-east-1 \
  --contains POSTGRES --raw
```

Use this to verify parameters before tagging or exporting.

---

## 4. Seed from `.env`

**Script:** `ssm-seed-from-env.sh`

Converts a structured `.env` file into a full Parameter Store setup, automatically handling plain vs. secure entries and tagging.

Example `.env`:

```dotenv
# service=postgres
POSTGRES_USER=mow
# secret=true
POSTGRES_PASSWORD=super-secret
POSTGRES_DB=ok_db

# service=django
DEBUG=False
# secret=true
SECRET_KEY='…'
```

**Usage:**

```bash
./aws/scripts/ssm-seed-from-env.sh admin-cli-sso us-east-1 mow_3_0 stage .env --print-keys
```

To apply for real:

```bash
DRY_RUN=0 ./aws/scripts/ssm-seed-from-env.sh admin-cli-sso us-east-1 mow_3_0 prod .env \
  --kms-key-id alias/myapp/ssm \
  --extra-tag-file aws/tags/backend/extra.json \
  --print-keys
```

**Highlights:**

* Detects services from `# service=<name>` lines.
* Marks the next line as a secret if preceded by `# secret=true`.
* Builds tag layers like Docker Compose (`-f base.json -f service.json -f env.json`).
* Supports dry runs for safety.

---

## 5. Export Parameters to `.env`

**Script:** `ssm-export-env.sh`

Pulls parameters back out of SSM for EC2, local dev, or CI/CD deploy steps.

**Usage:**

```bash
# Instance role (no profile)
sudo ./aws/scripts/ssm-export-env.sh - us-east-1 mow_3_0 stage /opt/app/.env

# Named profile
./aws/scripts/ssm-export-env.sh admin-cli-sso us-east-1 mow_3_0 prod ./out.env
```

Resulting `.env`:

```dotenv
# generated from SSM 2025-10-15T12:34:56Z
# project=mow_3_0 env=stage region=us-east-1

# service=django
SECRET_KEY='…'
DEBUG=False

# service=postgres
POSTGRES_DB=ok_db
POSTGRES_USER=mow
POSTGRES_PASSWORD='…'
```

**Options:**

* `--service <name>` – only export one service.
* `--no-decrypt` – skip decryption for SecureString.
* Output permissions set to `600`.

---

Absolutely — here’s the **revised section 6 (“Tagging Parameters After Creation”)** rewritten to match your **new tagging model and scripts** from the updated *Tagging and Billing* guide.

---

Perfect — yes, that’s exactly how you’d want to do it in MkDocs: keep this section concise and link to the canonical tagging reference.

Here’s the **shortened version** of Section 6 that you can drop directly into your `aws_ssm_parameter_store.md` file:

---

## 6. Tagging Parameters After Creation

If you created parameters before tagging was introduced, you can easily backfill or update tags using the same standardized tagging workflow used across all AWS resources.

Use the script:

```bash
aws/scripts/ssm-apply-tags.sh
```

This supports the same **layered tag files** (`-f base.json -f service.json -f env.json`), inline overrides (`--tag '{"Key":"mow:owner","Value":"team-name"}'`), and `DRY_RUN` safety flag as the rest of your tagging tools.

Example:

```bash
DRY_RUN=0 ./aws/scripts/ssm-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/stage.json \
  --name "mow-3-0-backend-postgres-stage" \
  -- /mow_3_0/backend/postgres/stage/POSTGRES_DB
```

For full usage details, including advanced options and tag merging behavior, see the **[Tagging Script (SSM by name/ID)](aws_tagging_guide.md#tagging-script-ssm-by-nameid)** section in `aws_tagging_guide.md`.

---

## 7. SSM: Deleting Parameters

This toolkit includes two safe-by-default scripts for removing parameters from AWS Systems Manager Parameter Store. Both support **`DRY_RUN=1` (default)** so you can preview what would be deleted before actually removing anything.

---

### Delete a single parameter

**Script path:** `aws/scripts/ssm-delete-param.sh`
**Purpose:** Delete one parameter by its full name (path). Optionally print its tags before deletion.

#### Usage

```bash
./aws/scripts/ssm-delete-param.sh <aws-profile> <region> <name> [--print-tags]
```

#### Examples

```bash
# Preview (default DRY_RUN=1): show metadata and the delete command
./aws/scripts/ssm-delete-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/postgres/stage/POSTGRES_DB --print-tags

# Actually delete
DRY_RUN=0 ./aws/scripts/ssm-delete-param.sh admin-cli-sso us-east-1 \
  /mow_3_0/backend/django/stage/SECRET_KEY
```

#### Notes

* Prints parameter type, version, ARN, and last modified time.
* `--print-tags` shows current tag keys/values if permitted.
* Requires IAM permissions: `ssm:GetParameter`, `ssm:ListTagsForResource` (optional), `ssm:DeleteParameter`.
* Deleting a parameter also deletes any tags associated with it.

---

## 8. Delete by path (recursive)

**Script path:** `aws/scripts/ssm-delete-by-path.sh`
**Purpose:** Delete **all** parameters under a given **path prefix** (recursively), optionally narrowed by a substring filter.

#### Usage

```bash
./aws/scripts/ssm-delete-by-path.sh <aws-profile> <region> <path-prefix> \
  [--contains <substr>] [--print-names]
```

#### Examples

```bash
# Preview deletion of everything under a project backend
./aws/scripts/ssm-delete-by-path.sh admin-cli-sso us-east-1 /mow_3_0/backend/ --print-names

# Delete for real
DRY_RUN=0 ./aws/scripts/ssm-delete-by-path.sh admin-cli-sso us-east-1 /mow_3_0/backend/

# Delete only items that contain 'POSTGRES' anywhere in the name
DRY_RUN=0 ./aws/scripts/ssm-delete-by-path.sh admin-cli-sso us-east-1 /mow_3_0/backend/ --contains POSTGRES
```

#### How it works

* Enumerates names with `get-parameters-by-path --recursive` (handles pagination).
* Deletes in **batches of 10** using `delete-parameters`.
* With `--print-names`, shows a numbered list of matched names before deletion.
* Requires IAM permissions: `ssm:GetParametersByPath`, `ssm:DeleteParameters`.
* Deleting a parameter also deletes any tags associated with it.

---

### Safety & best practices

* **Dry run first.** Both scripts default to `DRY_RUN=1` and show exactly what would be deleted.
* **Use a trailing slash** in prefixes (e.g., `/mow_3_0/backend/`) to avoid unintended partial matches.
* **Scope with `--contains`** when pruning a subset (e.g., one service).
* **Backups:** If you need to snapshot values before deletion, use `ssm-export-env.sh` to export to a `.env` file.
* **Access:** Ensure your profile/role has required SSM permissions (and region is correct).


---

## 9. Permissions Required

The following IAM actions are needed for these scripts:

* `ssm:PutParameter`
* `ssm:AddTagsToResource`
* `ssm:ListTagsForResource`
* `ssm:GetParametersByPath`
* `ssm:GetParameter`
* `kms:Encrypt` (for SecureString)
* `kms:Decrypt` (for export with decryption)

---

## 10. Tips

* Keep tag files reusable across EC2 and SSM (arrays of `{Key,Value}`).
* Tag all secrets and configs with environment and service.
* Use `--print-keys` in CI logs for visibility without exposing values.
* Rotate secrets by updating the same parameter path (new version is created automatically).

---

## Summary

Parameter Store is now your **central source of configuration truth**:

* Configuration lives in AWS, not `.env` files.
* Secrets are encrypted by KMS.
* Tags tie parameters to owners, projects, and billing.
* Scripts handle creation, tagging, seeding, and export with consistent DRY_RUN safety.
