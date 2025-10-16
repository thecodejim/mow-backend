# AWS: Tagging and Billing

## What Tagging Is (and Why It Matters)

Tags are **key–value pairs** you attach to AWS resources to describe and organize them.
They make it possible to:

* **Understand your AWS costs** — e.g., cost per project, per environment, or per team.
* **Track deployments** — know which code version or commit deployed which instance.
* **Automate management** — scripts and tools can find or clean up resources by tags.
* **Secure and govern** — enforce that all resources have proper owners and environments.

Tagging turns a chaotic cloud into an **accountable, searchable system**.

---

## The Tagging Philosophy for This Project

We use a consistent, **prefix-based tag schema** to keep ownership and automation clear.
All custom tags start with `mow:` to avoid conflicts with AWS system tags.

### Core tag keys

| Key               | Example Value                     | Purpose                            |
|-------------------|-----------------------------------|------------------------------------|
| `mow:project`     | `mow-3-0`                         | Identifies the overall project     |
| `mow:component`   | `backend`, `ios`                  | Component/application area         |
| `mow:service`     | `django`, `postgres`              | Sub-service (optional)             |
| `mow:environment` | `dev`, `stage`, `prod`            | Deployment environment             |
| `mow:owner`       | `james`                           | Human or team responsible          |
| `mow:managed-by`  | `manual`, `gh-actions`            | Creation/maintenance mechanism     |
| `mow:cost-center` | `ops-aws-ec2`, `ops-aws-s3`       | Cost tracking label                |
| `mow:repo`        | `github.com/your-org/mow-backend` | Source repository                  |
| `mow:git-sha`     | `a1b2c3d`                         | Short commit SHA at deploy time    |
| `mow:version`     | `backend@2025.10.0`               | Version or container tag           |
| `Name`            | `mow-3-0-backend-django-dev`      | Human-readable name in AWS Console |

### Example tag set for an EC2 instance

| Key               | Value                             |
|-------------------|-----------------------------------|
| `Name`            | `mow-3-0-backend-prod`            |
| `mow:project`     | `mow-3-0`                         |
| `mow:environment` | `prod`                            |
| `mow:owner`       | `james`                           |
| `mow:managed-by`  | `manual`                          |
| `mow:repo`        | `github.com/your-org/mow-backend` |
| `mow:git-sha`     | `a1b2c3d`                         |
| `mow:version`     | `backend@2025.10.0`               |

---

## Naming Conventions

**Tag names are case-sensitive.**
Use lowercase, hyphens for separation, and prefix custom tags with `mow:`.

Examples:

* `mow:cost-center`
* `mow:environment`
* `mow:git-sha`

This avoids conflicts with AWS system tags (e.g., `aws:cloudformation:stack-name`) and simplifies automation.

---

## Local Setup

You’ll need:

* **AWS CLI v2**, authenticated via SSO
  `aws sso login --profile admin-cli-sso`
* **jq** for JSON manipulation

  * macOS: `brew install jq`
  * Ubuntu/Debian: `sudo apt install jq`

---

## Tag Files & Layering Model

We store reusable tag fragments under `aws/tags/`. The **layering** model lets you compose a final tag set by stacking files in explicit order (similar to Docker Compose):

* Pass one or more files with **`-f <file>`**, in order.
* Each file is a **JSON array** of `{"Key":"...","Value":"..."}`.
* **Later files override earlier files** when keys collide (“last write wins”).
* After files are merged, **dynamic overrides** are added last via `--tag "Key:Value"` and optional `--name`.

Example structure (from this repo):

```
aws/
  tags/
    backend/
      base.json
      django.json
      stage.json
      prod.json
    ios/
    aos/
```

### Example file contents

`aws/tags/backend/base.json`

```json
[
  {"Key":"mow:project","Value":"mow-3-0"},
  {"Key":"mow:component","Value":"backend"},
  {"Key":"mow:owner","Value":"james"},
  {"Key":"mow:managed-by","Value":"manual"},
  {"Key":"mow:cost-center","Value":"ops-aws-ec2"},
  {"Key":"mow:repo","Value":"github.com/your-org/mow-backend"}
]
```

`aws/tags/backend/django.json`

```json
[
  {"Key":"mow:service","Value":"django"}
]
```

`aws/tags/backend/stage.json`

```json
[
  {"Key":"mow:environment","Value":"stage"}
]
```

> Compose them in any order you want. Later files win on duplicate keys.

---

## Tagging Script (EC2 by ID)

**Script path:** `aws/scripts/ec2-apply-tags.sh`

**Purpose:** Apply standardized + layered tags to EC2-family resources (instances, volumes, SGs, subnets, route tables, ENIs, etc.) using **resource IDs**.

### How it works

1. Start with an empty tag list.
2. For each `-f <file>` in order: merge into the list. **Later files override earlier files** by `Key`.
3. Inject dynamic tags (always last):

   * `mow:git-sha` from `GIT_SHA` (or `unknown`)
   * `mow:version` from `APP_VERSION` (or `unknown`)
   * `mow:managed-by` = `cicd` if running in CI; else `manual`
   * `mow:tagged-at` = UTC timestamp
   * Optional `Name` if `--name` is given
4. Apply explicit overrides at the very end via **`--tag '<JSON object>'`** (repeatable, last write wins), where the JSON is:

   * `{"Key":"<key>","Value":"<value>"}`
   * Example: `--tag '{"Key":"mow:owner","Value":"platform-team"}'`
5. Send the merged tag array to `aws ec2 create-tags`.

### Usage

```bash
export GIT_SHA=$(git rev-parse --short HEAD)
export APP_VERSION="backend@2025.10.0"

# Dry run (default) – preview what WOULD be applied:
./aws/scripts/ec2-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/django.json \
  -f aws/tags/backend/stage.json \
  --name "mow-django-stage-web-1" \
  --tag '{"Key":"mow:owner","Value":"platform-team"}' \
  --print-keys \
  -- i-0123abc vol-0456def
```

Output style mirrors our cleanup scripts:

* Announces **DRY_RUN=1 (default)** and prints the **resolved final tag set** (pretty JSON).
* If `--print-keys` is set, prints a concise, **numbered list of keys**.
* Clearly states **“DRY RUN — would apply …”**.

To actually apply tags:

```bash
DRY_RUN=0 ./aws/scripts/ec2-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/django.json \
  -f aws/tags/backend/prod.json \
  --name "mow-django-prod-web-1" \
  --tag '{"Key":"mow:owner","Value":"platform-team"}' \
  --print-keys \
  -- i-0abc123 i-0def456
```

With `DRY_RUN=0`:

* After a successful apply, if `--print-keys` was provided, it prints **“Applied tag keys”** for confirmation.

### Options

* `-f <file>`: JSON array of `{"Key","Value"}`; repeatable; **order matters**.
* `--name <NAME>`: sets the `Name` tag.
* `--tag '<JSON object>'`: add/override one tag; repeatable; **applied last**.

  * Must be an object like `{"Key":"...","Value":"..."}` (quote appropriately for your shell; single quotes are recommended).
* `--print-keys`: print a concise list of keys.

  * With dry run: **“DRY RUN — would apply the following tag keys”**
  * With apply: **“Applied tag keys”**

### Notes

* The script warns if the final tag count exceeds ~50 (AWS per-resource limit).
* Resource IDs go **last** (after `--`) so long ID lists don’t collide with options.

---

## Using Tags in CI/CD

Typical pipeline snippet (GitHub Actions example):

```bash
export GIT_SHA="${GITHUB_SHA::7}"
export APP_VERSION="backend@${GITHUB_RUN_NUMBER}"

# Preview during a plan step:
./aws/scripts/ec2-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/django.json \
  -f aws/tags/backend/prod.json \
  --name "mow-django-prod-web-${GITHUB_RUN_NUMBER}" \
  --tag '{"Key":"mow:owner","Value":"platform-team"}' \
  --print-keys \
  -- i-0123abc

# Then apply in a deploy step:
DRY_RUN=0 ./aws/scripts/ec2-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/django.json \
  -f aws/tags/backend/prod.json \
  --name "mow-django-prod-web-${GITHUB_RUN_NUMBER}" \
  --tag '{"Key":"mow:owner","Value":"platform-team"}' \
  --print-keys \
  -- i-0123abc
```

Benefits:

* Each run **explicitly documents** the files used (`-f … -f …`).
* Overrides are obvious in logs (`--tag '<JSON object>'`).
* Keys are printed for auditability when `--print-keys` is set.

---

## Tagging Script (SSM by name/ID)

**Purpose:** Apply standardized **layered tags** to AWS Systems Manager (SSM) resources using the native SSM API (`add-tags-to-resource`). Use this for **Parameter Store** names (and other SSM resource types) when you have the resource **name/ID**, not an ARN.

**Script path:** `aws/scripts/ssm-apply-tags.sh`

#### How it works (layering model)

1. Start from an empty tag **array** `[]`.
2. For each `-f <file>` in order, merge the JSON **array** of `{Key,Value}` objects into the list. **Later files override earlier** entries by `Key` (“last write wins”).
3. Inject dynamic tags (always last):

   * `mow:git-sha` from `GIT_SHA` (or `unknown`)
   * `mow:version` from `APP_VERSION` (or `unknown`)
   * `mow:managed-by` = `cicd` if running in CI; else `manual`
   * `mow:tagged-at` = UTC timestamp
   * Optional `Name` via `--name`
4. Apply explicit overrides at the very end via **`--tag '<JSON object>'`** (repeatable), where the JSON is `{"Key":"<key>","Value":"<value>"}`.
5. Call `aws ssm add-tags-to-resource` for each target.

> Default `--resource-type` is **`Parameter`**. For Parameter Store, pass the parameter **name** (e.g., `/path/to/param`) after `--`.

#### Usage

Dry run (default — previews exactly what **would** be applied):

```bash
export GIT_SHA=$(git rev-parse --short HEAD)
export APP_VERSION="backend@2025.10.0"

./aws/scripts/ssm-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/stage.json \
  --name "mow-3-0-backend-postgres-stage" \
  --print-keys \
  -- /mow_3_0/backend/postgres/stage/POSTGRES_DB
```

Apply for real:

```bash
DRY_RUN=0 ./aws/scripts/ssm-apply-tags.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/postgres.json \
  -f aws/tags/backend/prod.json \
  --name "mow-3-0-backend-postgres-prod" \
  --print-keys \
  -- /mow_3_0/backend/postgres/prod/POSTGRES_DB
```

#### Options

* `-f <file>`: JSON **array** of `{"Key":"...","Value":"..."}`; repeatable; **order matters**.
* `--name <NAME>`: sets the `Name` tag.
* `--tag '<JSON object>'`: add/override a single tag; repeatable; applied **last**.

  * Must be an object like `{"Key":"...","Value":"..."}` (single-quote for shell safety).
* `--resource-type <TYPE>`: SSM resource type (default `Parameter`).
* `--print-keys`: prints a concise list of keys (DRY RUN says “would apply”; real apply says “Applied tag keys”).
* `DRY_RUN` env var: `1` (default) previews; `0` applies.

#### Notes

* Warns if > ~50 tags (AWS per-resource limit).
* Resource names/IDs go **last** (after `--`) so long lists don’t collide with options.

---

## Tagging Script (by ARN)

**Purpose:** Apply standardized **layered tags** to arbitrary AWS resources by **ARN** using the Resource Groups Tagging API. Use this when tagging non-EC2 resources (S3, RDS, Lambda, IAM, SSM, etc.) or EC2 resources by ARN instead of ID.

**Script path:** `aws/scripts/tag-resources-by-arn.sh`

#### How it works (layering model)

1. Start from an empty tag **map** `{}` (internal representation).
2. For each `-f <file>` in order, **normalize the file to a map and merge** it. **Later files override earlier keys** (“last write wins”).

   * Each `-f` file may be **either**:

     * a JSON **array** of `{Key,Value}` objects (preferred; reuse the same files as EC2/SSM), **or**
     * a JSON **map/object** of `"Key":"Value"` pairs.
3. Inject dynamic tags (always last):

   * `mow:git-sha`, `mow:version`, `mow:managed-by`, `mow:tagged-at`, and optional `Name`.
4. Apply explicit overrides at the very end via **`--tag '<JSON object>'`** (repeatable), where the JSON is:

   * `{"Key":"<key>","Value":"<value>"}`
5. Call `aws resourcegroupstaggingapi tag-resources` with the merged **map**.

#### Usage

Dry run (default — previews exactly what **would** be applied):

```bash
export GIT_SHA=$(git rev-parse --short HEAD)
export APP_VERSION="backend@2025.10.0"

./aws/scripts/tag-resources-by-arn.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/django.json \
  -f aws/tags/backend/stage.json \
  --name "mow-django-stage-web-1" \
  --tag '{"Key":"mow:owner","Value":"platform-team"}' \
  --print-keys \
  -- arn:aws:s3:::my-bucket arn:aws:rds:us-east-1:123456789012:db:mydb
```

Apply for real:

```bash
DRY_RUN=0 ./aws/scripts/tag-resources-by-arn.sh admin-cli-sso us-east-1 \
  -f aws/tags/backend/base.json \
  -f aws/tags/backend/django.json \
  -f aws/tags/backend/prod.json \
  --name "mow-django-prod-web-1" \
  --tag '{"Key":"mow:owner","Value":"platform-team"}' \
  --print-keys \
  -- arn:aws:ec2:us-east-1:123456789012:instance/i-0abc123
```

#### Options

* `-f <file>`: JSON **array** of `{Key,Value}` **or** JSON **map/object** of `"Key":"Value"` pairs; repeatable; **order matters** (later wins).
* `--name <NAME>`: sets the `Name` tag.
* `--tag '<JSON object>'`: add/override a single tag; repeatable; applied **last**.

  * Must be an object like `{"Key":"...","Value":"..."}` (single-quote for shell safety).
* `--print-keys`: prints a concise list of keys (DRY RUN says “would apply”; real apply says “Applied tag keys”).
* `DRY_RUN` env var: `1` (default) previews; `0` applies.

#### Notes

* The script **auto-converts array files to a map internally** so you can keep a single set of `*.json` array files for all scripts.
* Warns if > ~50 tags (AWS per-resource limit).
* ARNs go **last** (after `--`) so long lists don’t collide with options.

---

## Integrating Tags with Billing

### 1) Activate Tags as Cost Allocation Tags

1. Open **Billing Console → Cost Allocation Tags**.
2. Activate the desired tags (`mow:project`, `mow:cost-center`, etc.).
3. AWS will begin attributing costs to these tags going forward.
   *(Propagation to Cost Explorer can take up to ~24 hours.)*

### 2) Slice Costs in Cost Explorer

* Open **Cost Explorer** and **Group by → Tag**.
* Use views like:

  * “Cost by project” (`mow:project`)
  * “Cost by cost-center” (`mow:cost-center`)
  * “Cost by environment” (`mow:environment`)
  * “Cost by owner” (`mow:owner`)

---

## Project-Level Tagging Best Practices

1. **Minimum set on every resource:**
   `mow:project`, `mow:component`, `mow:environment`, `mow:owner`, `mow:managed-by`, `mow:cost-center`, and `Name`.
2. **Tag early.**
   Bake tags into IaC, launch templates, or CI/CD steps.
3. **Keep names consistent.**
   Lowercase, hyphen-separated, `mow:` prefix.
4. **Don’t forget infra.**
   Tag VPCs, subnets, gateways, security groups.
5. **Regular reviews.**
   Use inventory/cleanup scripts to catch and fix gaps.

---

## Summary

* The **layering model** (`-f file -f file …`) makes every tagging decision explicit and reproducible.
* Dynamic overrides via `--tag "Key:Value"` (and `--name`) are applied last.
* `--print-keys` plus the **DRY_RUN** default aligns logs across local and CI, making changes easy to audit.
* Activating cost allocation tags unlocks clean project-level cost visibility.
* Over time, you can add enforcement (SCP/IAM/Config) as needed.

---
