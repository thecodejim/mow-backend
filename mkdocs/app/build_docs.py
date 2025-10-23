import os, shutil, subprocess, tempfile, json, re
from dataclasses import dataclass
from pathlib import Path
from jinja2 import Template

HERE = Path(__file__).parent


@dataclass
class BuildConfig:
    gh_repos: str
    gh_pat: str
    openapi_repo: str
    openapi_path: str
    site_name: str
    site_url: str
    api_url: str
    out_dev: str
    out_api: str


def parse_repos(gh_repos_csv: str):
    """
    Accepts entries like:
      org/repo
      org/repo@branch
      https://github.com/org/repo.git@branch
    """
    repos = []
    for raw in filter(None, [x.strip() for x in gh_repos_csv.split(",")]):
        branch = None
        if "@" in raw:
            raw, branch = raw.rsplit("@", 1)
        if raw.startswith("http"):
            m = re.search(r"github\.com[/:]([^/]+)/([^/.]+)", raw)
            if not m:
                continue
            org, name = m.group(1), m.group(2)
            url = raw
        else:
            org, name = raw.split("/", 1)
            url = f"https://github.com/{org}/{name}.git"
        repos.append({"org": org, "name": name, "url": url, "branch": branch})
    return repos


def git_clone_or_pull(repo_url: str, dest: Path, branch: str | None, pat: str):
    # Inject PAT into https URL (read-only)
    if pat and repo_url.startswith("https://"):
        url = repo_url.replace("https://", f"https://{pat}@")
    else:
        url = repo_url
    if (dest / ".git").exists():
        # fetch
        subprocess.run(["git", "-C", str(dest), "fetch", "--all", "--prune", "--quiet"], check=True)
    else:
        subprocess.run(["git", "clone", "--depth", "1", url, str(dest)], check=True)
    if branch:
        subprocess.run(["git", "-C", str(dest), "checkout", "-q", branch], check=True)
        subprocess.run(["git", "-C", str(dest), "pull", "--ff-only", "--quiet"], check=True)


def copy_docs_sources(repos, workspace: Path, cfg: BuildConfig):
    site_docs = workspace / "site_docs"
    site_docs.mkdir(parents=True, exist_ok=True)

    sections = []
    for r in repos:
        slug = f"{r['org']}-{r['name']}"
        dest = workspace / "repos" / slug
        dest.mkdir(parents=True, exist_ok=True)
        git_clone_or_pull(r["url"], dest, r["branch"], os.getenv("GH_PAT", ""))

        docs_dir = dest / "docs"
        if not docs_dir.exists():
            # stub so repo still shows up
            (docs_dir).mkdir(parents=True, exist_ok=True)
            (docs_dir / "index.md").write_text(f"# {r['name']}\n\nDocs not found in this repo yet.\n")

        # copy to a namespaced folder under site_docs
        target = site_docs / slug
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(docs_dir, target)

        sections.append({"title": r["name"], "folder": slug})

    # Create a friendly landing page
    (site_docs / "index.md").write_text(
        "# Developer Documentation\n\n"
        "Welcome! Choose a section below:\n\n" +
        "\n".join([f"- [{s['title']}]({s['folder']}/index.md)" for s in sections]) +
        f"\n\n- [API Reference]({cfg.api_url})\n"
    )
    return site_docs


def copy_changelog_if_exists(site_docs: Path):
    """
    Copy CHANGELOG.md from /opt/app if it exists into the docs root.
    This makes it available as a top-level page in the site.
    """
    changelog_src = Path("/opt/app/CHANGELOG.md")
    if changelog_src.exists():
        changelog_dst = site_docs / "changelog.md"
        shutil.copy2(changelog_src, changelog_dst)
        print(f"✓ Copied CHANGELOG.md to docs")
    else:
        print(f"⚠ CHANGELOG.md not found at {changelog_src}")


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


def render_mkdocs_yaml(workspace: Path, cfg: BuildConfig):
    tpl = (HERE / "mkdocs.yml.j2").read_text()
    yaml = Template(tpl).render(
        site_name=cfg.site_name,
        site_url=cfg.site_url,
        docs_dir=str((workspace / "site_docs").resolve()),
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
    # only clear contents we manage; keep the mount point
    _safe_clean_dir(out_api)

    # Copy or convert the OpenAPI file
    openapi_json = out_api / "openapi.json"

    if cfg.openapi_repo and cfg.openapi_path:
        # find checkout
        slug = cfg.openapi_repo.replace("/", "-")
        src_root = workspace / "repos" / slug
        src = src_root / cfg.openapi_path
        if not src.exists():
            # fallback message
            openapi_json.write_text('{"openapi":"3.0.0","info":{"title":"API","version":"0.0.0"},"paths":{}}')
        else:
            if src.suffix.lower() in (".yaml", ".yml"):
                # quick yaml -> json
                import yaml, json as _json
                with open(src, "r") as f:
                    data = yaml.safe_load(f)
                openapi_json.write_text(_json.dumps(data))
            else:
                shutil.copy2(src, openapi_json)
    else:
        # stub
        openapi_json.write_text('{"openapi":"3.0.0","info":{"title":"API","version":"0.0.0"},"paths":{}}')

    # Write a Swagger UI index that loads /api/openapi.json
    (out_api / "index.html").write_text((HERE / "swagger_index.html").read_text())


def run_build(cfg: BuildConfig, trigger: str, payload):
    print(f"==> Building docs (trigger={trigger})")
    with tempfile.TemporaryDirectory() as tmpdir:
        workspace = Path(tmpdir)

        repos = parse_repos(cfg.gh_repos)
        if not repos:
            raise RuntimeError("GH_REPOS is empty or invalid")

        # 1) gather docs
        site_docs = copy_docs_sources(repos, workspace, cfg)

        # 1.5) Copy changelog from host if available
        copy_changelog_if_exists(site_docs)

        # 2) mkdocs.yml
        mkdocs_yaml = render_mkdocs_yaml(workspace, cfg)

        # 3) mkdocs build -> developer site
        build_mkdocs(mkdocs_yaml, Path(cfg.out_dev))

        # 4) swagger UI -> api site
        build_swagger_ui(workspace, cfg)

    print("==> Docs build complete")