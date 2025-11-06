import os, shutil, subprocess, tempfile, json, re
from dataclasses import dataclass
from pathlib import Path
from jinja2 import Template

HERE = Path(__file__).parent


@dataclass
class BuildConfig:
    gh_pat: str
    # Individual repo configs
    mkdocs_index_repo: str
    project_docs_repo: str
    design_docs_repo: str
    backend_docs_repo: str
    ios_docs_repo: str
    aos_docs_repo: str
    api_docs_repo: str
    # OpenAPI configs
    openapi_admin_path: str
    openapi_volunteer_path: str
    # Site configs
    site_name: str
    site_url: str
    api_url: str
    out_dev: str
    out_api: str


def parse_repo_url(repo_spec: str):
    """
    Parse repo specification into components.
    Accepts: org/repo, org/repo@branch, or full GitHub URLs
    """
    if not repo_spec:
        return None

    branch = None
    if "@" in repo_spec:
        repo_spec, branch = repo_spec.rsplit("@", 1)

    if repo_spec.startswith("http"):
        m = re.search(r"github\.com[/:]([^/]+)/([^/.]+)", repo_spec)
        if not m:
            return None
        org, name = m.group(1), m.group(2)
        url = repo_spec
    else:
        if "/" not in repo_spec:
            return None
        org, name = repo_spec.split("/", 1)
        url = f"https://github.com/{org}/{name}.git"

    return {"org": org, "name": name, "url": url, "branch": branch, "slug": f"{org}-{name}"}


def git_clone_or_pull(repo_url: str, dest: Path, branch: str | None, pat: str):
    # Inject PAT into https URL (read-only)
    if pat and repo_url.startswith("https://"):
        url = repo_url.replace("https://", f"https://{pat}@")
    else:
        url = repo_url
    if (dest / ".git").exists():
        subprocess.run(["git", "-C", str(dest), "fetch", "--all", "--prune", "--quiet"], check=True)
    else:
        subprocess.run(["git", "clone", "--depth", "1", url, str(dest)], check=True)
    if branch:
        subprocess.run(["git", "-C", str(dest), "checkout", "-q", branch], check=True)
        subprocess.run(["git", "-C", str(dest), "pull", "--ff-only", "--quiet"], check=True)


def _safe_clean_dir(dir_path: Path):
    """
    Remove *contents* of a directory but keep the directory itself.
    Works safely with bind mounts where removing the mount root would fail.
    """
    dir_path.mkdir(parents=True, exist_ok=True)
    for entry in dir_path.iterdir():
        try:
            if entry.is_symlink() or entry.is_file():
                entry.unlink(missing_ok=True)
            elif entry.is_dir():
                shutil.rmtree(entry)
        except Exception as e:
            print(f"warn: could not remove {entry}: {e}")


def _sync_tree(src: Path, dst: Path):
    """
    Copy src/* into dst/, after clearing dst contents.
    """
    _safe_clean_dir(dst)
    for item in src.iterdir():
        target = dst / item.name
        if item.is_dir():
            shutil.copytree(item, target)
        else:
            shutil.copy2(item, target)


def _copy_file(src: Path, dst: Path):
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)


def copy_docs_sources(repos, workspace: Path, cfg: BuildConfig):
    """
    For each repo:
      - Clone/fetch
      - Ensure a docs/ exists (stub index.md if needed)
      - Copy docs/ into site_docs/<org-repo>/
      - Copy README.md (root) -> site_docs/<org-repo>/readme.md  (lowercase to avoid MkDocs alias conflict)
      - Copy CHANGELOG.md (root) -> site_docs/<org-repo>/CHANGELOG.md (stub if missing)
    """
    site_docs = workspace / "site_docs"
    site_docs.mkdir(parents=True, exist_ok=True)

    # Handle main index from mkdocs_index_repo
    if cfg.mkdocs_index_repo:
        repo_info = parse_repo_url(cfg.mkdocs_index_repo)
        if repo_info:
            dest = workspace / "repos" / repo_info["slug"]
            dest.mkdir(parents=True, exist_ok=True)
            git_clone_or_pull(repo_info["url"], dest, repo_info["branch"], cfg.gh_pat)

            index_src = dest / "docs" / "mkdocs_index.md"
            if index_src.exists():
                _copy_file(index_src, site_docs / "index.md")
                # Delete from temp checkout so it doesn't appear in repo sections
                index_src.unlink()
            else:
                (site_docs / "index.md").write_text("# Developer Documentation\n\nWelcome to the developer docs.\n")

    sections = []

    # Process individual repos
    repo_configs = [
        (cfg.project_docs_repo, "project"),
        (cfg.design_docs_repo, "design"),
        (cfg.backend_docs_repo, "backend"),
        (cfg.ios_docs_repo, "ios"),
        (cfg.aos_docs_repo, "android"),
        (cfg.api_docs_repo, "api")
    ]

    for repo_spec, folder_name in repo_configs:
        if not repo_spec:
            continue

        repo_info = parse_repo_url(repo_spec)
        if not repo_info:
            continue

        dest = workspace / "repos" / repo_info["slug"]
        dest.mkdir(parents=True, exist_ok=True)
        git_clone_or_pull(repo_info["url"], dest, repo_info["branch"], cfg.gh_pat)

        # 1) Docs section
        docs_dir = dest / "docs"
        if not docs_dir.exists():
            docs_dir.mkdir(parents=True, exist_ok=True)
            (docs_dir / "index.md").write_text(
                f"# {folder_name.title()}\n\nDocs not found in this repo yet.\n"
            )

        # Copy docs/ to namespaced folder under site_docs
        target = site_docs / folder_name
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(docs_dir, target)

        # 2) README from repo root -> section (rename to avoid conflict with index.md)
        readme_src = dest / "README.md"
        readme_dst = target / "readme.md"  # <<< important: lowercase filename
        if readme_src.exists() and readme_src.is_file():
            _copy_file(readme_src, readme_dst)
        else:
            if not readme_dst.exists():
                readme_dst.write_text(f"# {folder_name.title()} – Readme\n\n_No README found in repo root._\n")

        # 3) CHANGELOG from repo root -> section
        changelog_src = dest / "CHANGELOG.md"
        changelog_dst = target / "CHANGELOG.md"
        if changelog_src.exists() and changelog_src.is_file():
            _copy_file(changelog_src, changelog_dst)
        else:
            if not changelog_dst.exists():
                changelog_dst.write_text("# Changelog\n\n_No entries yet._\n")

        # Special handling for backend repo - copy service READMEs
        if folder_name == "backend":
            copy_backend_service_readmes(dest, target)

        sections.append({"title": repo_info["name"], "folder": folder_name})

    return site_docs


def copy_backend_service_readmes(backend_repo_path: Path, target_dir: Path):
    """
    Copy service-specific READMEs from backend repo root directories
    """
    services_dir = target_dir / "services"
    services_dir.mkdir(parents=True, exist_ok=True)

    # List of expected service directories in backend repo root
    service_dirs = [
        "postgres", "redis", "caddy", "django", "supercronic",
        "otelcol", "prometheus", "loki", "tempo", "grafana",
        "postgres-exporter", "redis-exporter", "mkdocs"
    ]

    for service in service_dirs:
        service_path = backend_repo_path / service
        readme_src = service_path / "README.md"
        readme_dst = services_dir / f"{service}_readme.md"

        if readme_src.exists():
            _copy_file(readme_src, readme_dst)
        else:
            # Create stub if README doesn't exist
            readme_dst.write_text(f"# {service.title()} Service\n\n_No README found for this service._\n")


def render_mkdocs_yaml(workspace: Path, cfg: BuildConfig):
    tpl = (HERE / "mkdocs.yml.j2").read_text()
    yaml = Template(tpl).render(
        site_name=cfg.site_name,
        site_url=cfg.site_url,
        docs_dir=str((workspace / "site_docs").resolve()),
        api_url=cfg.api_url,
    )
    mk = workspace / "mkdocs.yml"
    mk.write_text(yaml)
    return mk


def build_mkdocs(mkdocs_yaml: Path, output_dir: Path):
    # Build to a temp dir first (atomic-ish), then sync into the bind mount
    with tempfile.TemporaryDirectory() as tmpbuild:
        tmp_out = Path(tmpbuild) / "site"
        subprocess.run(["mkdocs", "build", "-f", str(mkdocs_yaml), "-d", str(tmp_out)], check=True)
        output_dir.mkdir(parents=True, exist_ok=True)
        _sync_tree(tmp_out, output_dir)


def build_swagger_ui(workspace: Path, cfg: BuildConfig):
    out_api = Path(cfg.out_api)
    out_api.mkdir(parents=True, exist_ok=True)
    _safe_clean_dir(out_api)

    # Process both admin and volunteer OpenAPI specs
    specs = [
        ("admin", cfg.openapi_admin_path, "admin-api.json"),
        ("volunteer", cfg.openapi_volunteer_path, "volunteer-api.json")
    ]

    for api_type, openapi_path, filename in specs:
        openapi_json = out_api / filename

        if cfg.api_docs_repo and openapi_path:
            # find checkout
            repo_info = parse_repo_url(cfg.api_docs_repo)
            if repo_info:
                slug = repo_info["slug"]
                src_root = workspace / "repos" / slug
                src = src_root / openapi_path
                if src.exists():
                    if src.suffix.lower() in (".yaml", ".yml"):
                        import yaml, json as _json
                        with open(src, "r") as f:
                            data = yaml.safe_load(f)
                        openapi_json.write_text(_json.dumps(data))
                    else:
                        shutil.copy2(src, openapi_json)
                else:
                    openapi_json.write_text(
                        '{"openapi":"3.0.0","info":{"title":"' + api_type.title() + ' API","version":"0.0.0"},"paths":{}}')
            else:
                openapi_json.write_text(
                    '{"openapi":"3.0.0","info":{"title":"' + api_type.title() + ' API","version":"0.0.0"},"paths":{}}')
        else:
            # stub
            openapi_json.write_text(
                '{"openapi":"3.0.0","info":{"title":"' + api_type.title() + ' API","version":"0.0.0"},"paths":{}}')

    # Write a Swagger UI index that loads the JSON files - FIXED PATHS
    index_html = """<!DOCTYPE html>
<html>
<head>
    <title>API Documentation</title>
    <style>
        body { font-family: Arial, sans-serif; margin: 40px; }
        .api-link { display: block; margin: 20px 0; padding: 20px; border: 1px solid #ddd; text-decoration: none; color: #333; }
        .api-link:hover { background: #f5f5f5; }
    </style>
</head>
<body>
    <h1>API Documentation</h1>
    <a href="/admin/" class="api-link">
        <h2>Admin API</h2>
        <p>API documentation for administrative functions</p>
    </a>
    <a href="/volunteer/" class="api-link">
        <h2>Volunteer API</h2>
        <p>API documentation for volunteer portal functions</p>
    </a>
</body>
</html>"""
    (out_api / "index.html").write_text(index_html)

    # Create individual Swagger UI pages - FIXED PATHS
    for api_type, _, filename in specs:
        swagger_html = f"""<!DOCTYPE html>
<html>
<head>
    <title>{api_type.title()} API Documentation</title>
    <link rel="stylesheet" type="text/css" href="https://unpkg.com/swagger-ui-dist@3.52.5/swagger-ui.css" />
</head>
<body>
    <div id="swagger-ui"></div>
    <script src="https://unpkg.com/swagger-ui-dist@3.52.5/swagger-ui-bundle.js"></script>
    <script>
        SwaggerUIBundle({{
            url: '/{filename}',
            dom_id: '#swagger-ui',
            presets: [SwaggerUIBundle.presets.apis, SwaggerUIBundle.presets.standalone]
        }});
    </script>
</body>
</html>"""

        api_dir = out_api / api_type
        api_dir.mkdir(exist_ok=True)
        (api_dir / "index.html").write_text(swagger_html)


def cfg_from_env() -> BuildConfig:
    return BuildConfig(
        gh_pat=os.getenv("GH_PAT", ""),
        # Individual repo configs
        mkdocs_index_repo=os.getenv("MKDOCS_INDEX_REPO", ""),
        project_docs_repo=os.getenv("PROJECT_DOCS_REPO", ""),
        design_docs_repo=os.getenv("DESIGN_DOCS_REPO", ""),
        backend_docs_repo=os.getenv("BACKEND_DOCS_REPO", ""),
        ios_docs_repo=os.getenv("IOS_DOCS_REPO", ""),
        aos_docs_repo=os.getenv("AOS_DOCS_REPO", ""),
        api_docs_repo=os.getenv("API_DOCS_REPO", ""),
        # OpenAPI configs
        openapi_admin_path=os.getenv("OPENAPI_ADMIN_PATH", ""),
        openapi_volunteer_path=os.getenv("OPENAPI_VOLUNTEER_PATH", ""),
        # Site configs
        site_name=os.getenv("DOCS_SITE_NAME", "Developer Docs"),
        site_url=os.getenv("DOCS_SITE_URL", ""),
        api_url=os.getenv("DOCS_API_URL", "/api/"),
        out_dev="/out/developer",
        out_api="/out/api",
    )


def run_build(cfg: BuildConfig, trigger: str, payload):
    print(f"==> Building docs (trigger={trigger})")
    with tempfile.TemporaryDirectory() as tmpdir:
        workspace = Path(tmpdir)

        # 1) gather docs (+ per-repo README + CHANGELOG)
        copy_docs_sources(None, workspace, cfg)

        # 2) mkdocs.yml
        mkdocs_yaml = render_mkdocs_yaml(workspace, cfg)

        # 3) mkdocs build -> developer site
        build_mkdocs(mkdocs_yaml, Path(cfg.out_dev))

        # 4) swagger UI -> api site
        build_swagger_ui(workspace, cfg)

    print("==> Docs build complete")