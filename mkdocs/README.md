# MkDocs Builder Service

This service builds and publishes a **unified developer documentation site** and **OpenAPI documentation** from one or more GitHub repositories.  
It is designed to work both in **development** and **production** via Docker + Caddy and is triggered automatically when GitHub releases are published.

---

## ✅ Overview

The `mkdocs` service:

1. Clones the repositories listed in `GH_REPOS`
2. Reads each repo's `/docs` directory
3. Ensures each repo has:
   - `docs/index.md` (stubbed if missing)
   - `CHANGELOG.md` in the repo root (stubbed if missing)
4. Builds a combined MkDocs site:
   - Each repo becomes its own section
   - Each repo’s changelog appears under its section
   - An aggregate landing page links to Docs + Changelog per repo
5. Generates API documentation (Swagger UI) from:
   - A provided OpenAPI file, or
   - A stub if no OpenAPI source is configured
6. Outputs two static sites:
   - `developer/` (MkDocs)
   - `api/` (Swagger UI)
7. Caddy serves both via:
```

[https://developer](https://developer).<DOMAIN_NAME>
[https://api.developer](https://api.developer).<DOMAIN_NAME>

```

---

## 🧱 Directory Structure (inside container)

```

/app
├─ main.py              # FastAPI app (webhook + manual build)
├─ build_docs.py        # Main builder logic
├─ mkdocs.yml.j2        # MkDocs config template
└─ swagger_index.html   # Bare Swagger UI wrapper

/out
├─ developer/           # built mkdocs site
└─ api/                 # built swagger site

```

The `/out/*` paths are persisted via volumes and served by Caddy.

---

## 🔁 Build Triggers

### GitHub Webhook
Triggered when a **GitHub Release is published**.

- Caddy receives:
```

POST /hooks/github

```
- Forwarded to:
```

POST mkdocs:8001/webhook/github

```

Requires:
- `X-Hub-Signature-256` header (HMAC)
- Secret: `GH_WEBHOOK_SECRET`

If the signature/secret does not match, the payload is ignored.

---

### Manual Build

```

POST /build
Authorization: Bearer <DOCS_BUILD_TOKEN>

````

Example:

```bash
curl -X POST \
  -H "Authorization: Bearer $DOCS_BUILD_TOKEN" \
  http://localhost:8001/build
````

---

## ⚙️ Environment Variables

| Name                 | Required | Description                                |
| -------------------- | -------- | ------------------------------------------ |
| `GH_REPOS`           | ✅        | CSV: `org/repo@branch,org/repo2`           |
| `GH_PAT`             | ✅        | GitHub token for pull/clone                |
| `GH_WEBHOOK_SECRET`  | ✅        | HMAC for GitHub release events             |
| `DOCS_BUILD_TOKEN`   | ✅        | Manual build bearer token                  |
| `OPENAPI_REPO`       | ❌        | Repo holding OpenAPI definition            |
| `OPENAPI_PATH`       | ❌        | Path to OpenAPI file in repo               |
| `DOCS_SITE_NAME`     | ❌        | Display title (default: Developer Docs)    |
| `DOCS_SITE_URL`      | ❌        | Canonical site URL                         |
| `DOCS_API_URL`       | ❌        | URL to Swagger UI site                     |
| `DOCS_INITIAL_BUILD` | ❌        | Run initial build on boot (default: false) |

---

## 🔍 Repository Discovery

Each repository inside `GH_REPOS` is processed like:

```
org/repo@branch
```

* Cloned into a temporary workspace
* `docs/` is copied to `site_docs/<org-repo>/`
* If `docs/index.md` doesn’t exist → stub created
* If `CHANGELOG.md` root doesn’t exist → stub created
* Changelog gets placed under that repo folder in the built site

Example structure inside final site:

```
site_docs/
  org-repo/
    index.md
    CHANGELOG.md
    ...other docs...
```

---

## 📦 Output

### MkDocs (Developer Docs)

Written to:

```
/out/developer
```

Served by Caddy at:

```
https://developer.<DOMAIN_NAME>
```

### OpenAPI (Swagger UI)

Written to:

```
/out/api
```

Served by Caddy at:

```
https://api.developer.<DOMAIN_NAME>
```

---

## 🔨 Local Development

Build + start the mkdocs container:

```bash
docker compose -f docker-compose.base.yml -f docker-compose.dev.yml up --build mkdocs
```

Trigger build manually:

```bash
curl -X POST \
  -H "Authorization: Bearer $DOCS_BUILD_TOKEN" \
  http://localhost:8001/build
```

View logs:

```bash
docker compose logs -f mkdocs
```

---

## 📁 MkDocs Site Layout

The root page (`index.md`) is auto-generated and links to:

* Each repo’s Docs
* Each repo’s Changelog
* The API Reference site

Example:

```
- Repo A
  - Docs
  - Changelog
- Repo B
  - Docs
  - Changelog
- API Reference
```

MkDocs auto-nav will also place these in the sidebar.

---

## 🔐 Security + Notes

* GitHub webhook signatures validated with HMAC SHA-256
* Manual `/build` requires Bearer token
* Only release-published events trigger builds
* Repos are fetched shallowly (`--depth=1`)
* PAT embedded only in clone URL; temp workspace is deleted after build
* Output is copied into read-only volumes served by Caddy

---

## 🧱 Tech Stack

| Component       | Purpose                      |
| --------------- | ---------------------------- |
| FastAPI         | API surface + webhook        |
| MkDocs          | Static documentation builder |
| mkdocs-material | Theme                        |
| Swagger UI      | API reference viewer         |
| Git + GH_PAT    | Repo retrieval               |
| Docker          | Runtime                      |
| Caddy           | Public serving / HTTPS       |
| Jinja2          | mkdocs.yml templating        |

---

## 📦 Dependencies

* MkDocs
* mkdocs-material
* mkdocs-swagger-ui-tag
* Git
* Python 3.13
* Uvicorn

(Installed via Dockerfile.)

---

## ✅ Troubleshooting

### Docs site not updating

* Ensure `GH_REPOS` includes the correct repo/branch
* Trigger manual build; check logs

### Webhook rejected

* Verify `GH_WEBHOOK_SECRET` matches GitHub webhook config
* Confirm `X-Hub-Signature-256` present

### OpenAPI missing

* Check that `OPENAPI_REPO` and `OPENAPI_PATH` point to a valid file
* If missing, a stub is generated

---
