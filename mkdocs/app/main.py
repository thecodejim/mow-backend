import hmac, hashlib, os, json, base64
from fastapi import FastAPI, Header, Request, HTTPException
from fastapi.responses import PlainTextResponse
from build_docs import run_build, BuildConfig

app = FastAPI(title="Docs Builder")

def verify_signature(secret: str, raw_body: bytes, signature_header: str | None):
    if not signature_header or not signature_header.startswith("sha256="):
        return False
    expected = "sha256=" + hmac.new(
        secret.encode("utf-8"), raw_body, hashlib.sha256
    ).hexdigest()
    # constant-time comparison
    return hmac.compare_digest(expected, signature_header)

def cfg_from_env() -> BuildConfig:
    return BuildConfig(
        gh_repos=os.getenv("GH_REPOS",""),
        gh_pat=os.getenv("GH_PAT",""),
        openapi_repo=os.getenv("OPENAPI_REPO",""),
        openapi_path=os.getenv("OPENAPI_PATH",""),
        site_name=os.getenv("DOCS_SITE_NAME","Developer Docs"),
        site_url=os.getenv("DOCS_SITE_URL",""),
        api_url=os.getenv("DOCS_API_URL","/api/"),
        out_dev="/out/developer",
        out_api="/out/api",
    )

@app.get("/health", response_class=PlainTextResponse)
def health():
    return "ok"

@app.post("/webhook/github", response_class=PlainTextResponse)
async def github_webhook(
    request: Request,
    x_hub_signature_256: str | None = Header(default=None),
    x_github_event: str | None = Header(default=None),
):
    secret = os.getenv("GH_WEBHOOK_SECRET","")
    if not secret:
        raise HTTPException(status_code=500, detail="Missing GH_WEBHOOK_SECRET")

    raw = await request.body()
    if not verify_signature(secret, raw, x_hub_signature_256):
        raise HTTPException(status_code=401, detail="Invalid signature")

    # Only respond to Release -> published
    try:
        payload = await request.json()
    except Exception:
        payload = {}

    if x_github_event != "release":
        return "ignored (not a release event)"

    action = payload.get("action")
    if action != "published":
        return f"ignored (release action={action})"

    # Trigger build (always builds *all* repos to keep the site consistent)
    run_build(cfg_from_env(), trigger="github", payload=payload)
    return "build started"

@app.post("/build", response_class=PlainTextResponse)
async def manual_build(request: Request, authorization: str | None = Header(default=None)):
    token = os.getenv("DOCS_BUILD_TOKEN","")
    if not token:
        raise HTTPException(status_code=500, detail="Missing DOCS_BUILD_TOKEN")
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Missing bearer token")
    provided = authorization.split(" ",1)[1]
    if not hmac.compare_digest(provided, token):
        raise HTTPException(status_code=403, detail="Invalid token")

    run_build(cfg_from_env(), trigger="manual", payload=None)
    return "build started"

# Optional: initial build on container start
if os.getenv("DOCS_INITIAL_BUILD","false").lower() == "true":
    try:
        run_build(cfg_from_env(), trigger="startup", payload=None)
    except Exception as e:
        print("Initial build failed:", e)
