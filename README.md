# MOW 3.0 Backend

[![Changelog](https://img.shields.io/badge/changelog-view-blue)](./CHANGELOG.md)
[![Releases](https://img.shields.io/github/v/release/thecodejim/mow-backend)](https://github.com/thecodejim/mow-backend/releases)
[![Conventional Commits](https://img.shields.io/badge/Conventional%20Commits-1.0.0-yellow.svg)](https://conventionalcommits.org)

Django backend application with Docker-based deployment and automated releases.


## Features

- 🚀 Automated releases with Release-Please
- 📝 Auto-generated changelogs
- ✅ Conventional Commits enforcement
- 🐳 Multi-architecture Docker builds
- 📊 Full observability stack (Prometheus, Loki, Tempo, Grafana)

## Development Setup

After cloning the repository:

1. **Install git hooks** for commit message validation:
   ```bash
   make git-hooks
   ```

2. **Use conventional commit format** for all commits:
   ```bash
   git commit -m "feat(api): add new endpoint"
   git commit -m "fix(auth): resolve token expiration"
   git commit -m "docs: update README"
   ```

See [Conventional Commits](https://www.conventionalcommits.org/) for details.

## Release Process

Releases are automated:
1. Make conventional commits and push to `main`
2. Release-Please creates/updates a release PR
3. Review and merge the release PR
4. Deployment happens automatically

## Documentation

- **Developer Docs:** https://developer.exceptionallygood.software
- **API Reference:** https://api.developer.exceptionallygood.software
- **Changelog:** https://developer.exceptionallygood.software/changelog