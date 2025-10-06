import os
import json
from pathlib import Path
from django.core.management.base import BaseCommand
from django.test import RequestFactory
from drf_spectacular.views import SpectacularAPIView

# run with: python manage.py generate_openapi

# Where to put the files in your repo:
# repo_root/
#   api/
#     openapi-admin.json
#     openapi-volunteer.json
#
OUT_DIR = Path("/api")  # host ./api mounted here
OUT_DIR.mkdir(parents=True, exist_ok=True)

SCHEMAS = [
    ("admin",     "mow.apps.admin_portal.api.v1.urls",     "openapi-admin.json"),
    ("volunteer", "mow.apps.volunteer_portal.api.v1.urls", "openapi-volunteer.json"),
]


def _load_servers_mapping():
    """
    Load mapping from env var OPENAPI_SERVERS_JSON = '{"admin":"https://...","volunteer":"https://..."}'
    Returns a dict or {}.
    """
    raw = os.getenv("OPENAPI_SERVERS_JSON", "").strip()
    if not raw:
        return {}
    try:
        val = json.loads(raw)
        return val if isinstance(val, dict) else {}
    except Exception:
        return {}


def _get_server_url_for_label(label: str) -> str:
    """
    Priority:
      1) OPENAPI_SERVER_<LABEL>  e.g. OPENAPI_SERVER_ADMIN
      2) OPENAPI_SERVERS_JSON mapping
      3) sensible defaults for dev
    """
    env_key = f"OPENAPI_SERVER_{label.upper()}"
    v = os.getenv(env_key, "").strip()
    if v:
        return v

    mapping = _load_servers_mapping()
    if label in mapping and isinstance(mapping[label], str) and mapping[label].strip():
        return mapping[label].strip()

    # defaults (adjust as needed)
    defaults = {
        "admin": "https://admin.localhost/api/v1",
        "volunteer": "https://volunteer.localhost/api/v1",
    }
    return defaults.get(label, "https://admin.localhost/api/v1")


def _normalize_server_against_paths(server_url: str, paths: dict) -> str:
    """
    Prevent accidental double base path like server=https://host/api/v1 and
    paths starting with /api/v1/... (OpenAPI will join -> /api/v1/api/v1/...).

    If *all* path keys share a common first-segment prefix (e.g. '/api/v1'),
    and server_url already ends with that prefix, drop the prefix from server_url.
    """
    if not isinstance(paths, dict) or not paths:
        return server_url

    # Find common prefix like '/api/v1'
    try:
        path_keys = [p for p in paths.keys() if isinstance(p, str) and p.startswith("/")]
        if not path_keys:
            return server_url

        # Heuristic: detect a first two-segment prefix '/api/v1' or one-segment '/api'
        def first_n_segments(path: str, n: int) -> str:
            parts = [seg for seg in path.split("/") if seg]
            if len(parts) < n:
                return ""
            return "/" + "/".join(parts[:n])

        prefixes = []
        for n in (2, 1):
            pref = first_n_segments(path_keys[0], n)
            if pref and all(k.startswith(pref + "/") or k == pref for k in path_keys):
                prefixes.append(pref)

        # Prefer the longer (more specific) prefix if both match
        base_pref = prefixes[0] if prefixes else ""
        if not base_pref:
            return server_url

        # If server already endswith that prefix, strip it
        if server_url.rstrip("/").endswith(base_pref):
            return server_url.rstrip("/")[: -len(base_pref)] or "/"
    except Exception:
        return server_url

    return server_url


class Command(BaseCommand):
    help = "Generate OpenAPI JSON for admin and volunteer APIs into /api/"

    def handle(self, *args, **options):
        rf = RequestFactory()

        for label, urlconf, filename in SCHEMAS:
            view = SpectacularAPIView.as_view(urlconf=urlconf)
            request = rf.get("/schema/")  # path doesn't matter
            response = view(request)
            response.render()  # ensure .content is ready

            # drf-spectacular returns a DRF Response; .data is already a dict
            data = response.data if hasattr(response, "data") else json.loads(response.content or "{}")
            if not isinstance(data, dict):
                data = {}

            # Decide server per label
            server_url = _get_server_url_for_label(label)

            # Optional safety to avoid double /api/v1 with path keys
            server_url = _normalize_server_against_paths(server_url, data.get("paths") or {})

            # Inject servers
            data.setdefault("openapi", data.get("openapi") or "3.0.0")
            data["servers"] = [{"url": server_url, "description": f"{label} host"}]

            out_path = OUT_DIR / filename
            with out_path.open("w", encoding="utf-8") as fh:
                json.dump(data, fh, ensure_ascii=False, indent=2)

            self.stdout.write(self.style.SUCCESS(f"Wrote {label} schema -> {out_path} (server={server_url})"))
