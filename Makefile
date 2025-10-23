# Load .env file if it exists
ifneq (,$(wildcard .env))
  include .env
  export $(shell sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' .env)
endif


.PHONY: help

help: ## Show this help message
	@echo 'Usage: make [command]'
	@echo ''
	@echo 'Available commands:'
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	| awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-30s\033[0m %s\n", $$1, $$2}'

# git hooks

.PHONY: git-hooks

git-hooks: ## Install git hooks (Conventional Commits enforcement)
	@bash ./install-git-hooks.sh

# environment

DOCKER_COMPOSE_DEV := docker compose -f docker-compose.base.yml -f docker-compose.dev.yml
DOCKER_COMPOSE_PROD := docker compose -f docker-compose.base.yml -f docker-compose.prod.yml

.PHONY: dj_secret token-32 token-64 caddy-hash-password env prod-env

dj-secret: ## Generate a new 50 char django secret key using the container's python
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" django python generate_django_secret_key.py

token-32: ## Print a 32-byte hex secret from the django container
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" django openssl rand -hex 32

token-64: ## Print a 64-byte hex secret from the django container
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" django openssl rand -hex 64

caddy-hash-password: ## Generate a bcrypt hash for a password (prompted) using Caddy
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" caddy caddy hash-password

env: ## Copy env.dev.example → .env and edit. Warning: will overwrite any existing .env file!
	@read -p "This will overwrite .env. Continue? [y/N] " ans; \
	if [ "$$ans" = "y" ] || [ "$$ans" = "Y" ]; then \
		cp env.dev.example .env && nano .env; \
	else \
		echo "Aborted."; \
	fi

prod-env: ## Copy env.prod.example → .env and edit. Warning: will overwrite any existing .env file!
	@read -p "This will overwrite .env. Continue? [y/N] " ans; \
	if [ "$$ans" = "y" ] || [ "$$ans" = "Y" ]; then \
		cp env.prod.example .env && nano .env; \
	else \
		echo "Aborted."; \
	fi

# docker

.PHONY: build prod-build up up-detach restart rebuild ps logs down stop kill clean prune-orphans

build: ## Build development containers
	$(DOCKER_COMPOSE_DEV) build

prod-build: ## Build production containers
	$(DOCKER_COMPOSE_PROD) build

up: ## Start development environment
	$(DOCKER_COMPOSE_DEV) up

up-detach: ## Start development environment in detached (background) state
	$(DOCKER_COMPOSE_DEV) up -d

restart: ## This restarts the app in place (dev only)
	$(DOCKER_COMPOSE_DEV) restart

rebuild: down up ## This restarts the app and tears down the networks and volumes (dev only)

ps: ## List running Docker containers (dev only)
	$(DOCKER_COMPOSE_DEV) ps

logs: ## View logs (dev only)
	$(DOCKER_COMPOSE_DEV) logs -f

down: ## Stop development environment
	$(DOCKER_COMPOSE_DEV) down

stop: ## Stop containers gracefully with 10 second timeout (dev only)
	$(DOCKER_COMPOSE_DEV) stop -t 10

kill: ## Kill containers immediately (dev only)
	$(DOCKER_COMPOSE_DEV) kill

clean: ## Clean up volumes (dev only) Warning: deletes stored container data permanently!
	$(DOCKER_COMPOSE_DEV) down -v

prune-orphans: ## Remove docker orphan containers left over from old compose services
	@echo "🧹 Removing Docker orphan containers..."
	$(DOCKER_COMPOSE_DEV) down --remove-orphans

# caddy

# For trust caddy cert macos
CADDY_CONT ?= mow-backend-caddy-1
CA_PATH = /data/caddy/pki/authorities/local/root.crt
CA_LOCAL = caddy-local-root.crt

.PHONY: caddy-mac-trust

caddy-mac-trust: ## Copy caddy root cert into macos keychain (mac only)
	@docker cp $(CADDY_CONT):$(CA_PATH) $(CA_LOCAL)
	@sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain $(CA_LOCAL)
	@echo "✅ Trusted Caddy local CA on macOS"

# caddyfile formatting

CADDY_IMAGE ?= caddy:2.10.2-alpine
CADDY_DIR   ?= ./caddy

.PHONY: caddy-format-dev caddy-format-prod caddy-format caddy-format-check

caddy-format-dev:  ## Format ./caddy/Caddyfile.dev in place
	@docker run --rm -v "$(PWD)/$(CADDY_DIR):/work" -w /work $(CADDY_IMAGE) \
		caddy fmt --overwrite Caddyfile.dev

caddy-format-prod: ## Format ./caddy/Caddyfile.prod in place
	@docker run --rm -v "$(PWD)/$(CADDY_DIR):/work" -w /work $(CADDY_IMAGE) \
		caddy fmt --overwrite Caddyfile.prod

caddy-format: ## Format both dev & prod Caddyfiles
	@$(MAKE) caddy-format-dev
	@$(MAKE) caddy-format-prod

caddy-format-check: ## Check formatting (no changes; exits non-zero if would reformat)
	@docker run --rm -v "$(PWD)/$(CADDY_DIR):/work" -w /work $(CADDY_IMAGE) \
		sh -c 'caddy fmt --diff Caddyfile.dev && caddy fmt --diff Caddyfile.prod'

# postgres

.PHONY: pg-conninfo pg-tables

pg-conninfo: ## Show Postgres connection info (dev only) (postgres must be running)
	$(DOCKER_COMPOSE_DEV) exec postgres psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB" -c "\conninfo"

pg-tables: ## List tables in db via docker exec (dev only) (postgres must be running)
	$(DOCKER_COMPOSE_DEV) exec postgres psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB" -c "\dt"

# django

.PHONY: dj-test-health-internal dj-test-health-external dj-test-health-denied dj-shell dj-load-test-data dj-test \
        dj-coverage dj-coverage-html dj-coverage-annotate dj-ci-test dj-makemigrations dj-migrate dj-createsuperuser \
        dj-collectstatic dj-static-head dj-flush dj-openapi dj-restart dj-print-env

# Small helper to run the tool
define DJ_RUN_NO_DEPS
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" -w /app
endef

dj-print-env: ## Prints the environment variables for a running django container (dev only)
	$(DOCKER_COMPOSE_DEV) exec django env

dj-test-health-internal: ## Test django health check from internal IP
	$(DOCKER_COMPOSE_DEV) exec django curl -v http://localhost:8000/health/

dj-test-health-external: ## Test django health check with token (requires caddy-mac-trust)
	curl -v -H "X-Health-Token: ${HEALTH_CHECK_TOKEN}" https://admin.localhost/health/

dj-test-health-denied: ## Test that django health check is properly denied
	curl -v https://admin.localhost/health/ || echo "Expected 403"

dj-shell: ## Open shell in django container (dev only)
	$(DOCKER_COMPOSE_DEV) exec django bash

dj-load-test-data: ## Searches for and loads the contents of the named fixture into the django database (dev only)
	$(DOCKER_COMPOSE_DEV) exec django python manage.py loaddata /test-data/dj_test_data.json

dj-test: ## Run django tests (dev only)
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DJ_RUN_NO_DEPS) -e DJANGO_SETTINGS_MODULE=mow.settings.test django python manage.py test --keepdb

dj-coverage: ## Run tests with coverage (console; uses .coveragerc)
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DJ_RUN_NO_DEPS) -e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django sh -c "coverage erase && coverage run manage.py test && coverage report"

dj-coverage-html: ## Generate HTML coverage report at django/src/htmlcov/index.html
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DJ_RUN_NO_DEPS) -e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django sh -c "coverage erase && coverage run manage.py test && coverage html && echo 'Open ./django/src/htmlcov/index.html'"

dj-coverage-annotate: ## Write annotated files to django/src/cov_annotated/
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DJ_RUN_NO_DEPS) -e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django sh -c "coverage erase && coverage run manage.py test && coverage annotate -d cov_annotated && echo 'See ./django/src/cov_annotated/'"

dj-ci-test: ## Run django tests with ci-friendly args (no TTY, explicit exit on failures)
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DJ_RUN_NO_DEPS) -e DJANGO_SETTINGS_MODULE=mow.settings.test django python manage.py test

dj-makemigrations: ## Create new django migrations (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm django python manage.py makemigrations admin_portal accounts common volunteer_portal

dj-migrate: ## Run django migrations (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm django python manage.py migrate

dj-createsuperuser: ## Create django superuser (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm django python manage.py createsuperuser

dj-collectstatic: ## Collect django static files (dev only)
	$(DOCKER_COMPOSE_DEV) exec django python manage.py collectstatic --noinput

dj-static-head: ## Show first entries of collected static (dev only) (django must be running)
	$(DOCKER_COMPOSE_DEV) exec django ls -la /srv/collected-static | head

dj-flush: ## Flushes the django database (removes all records) (dev only) Warning: all data will be deleted from the database!
	$(DOCKER_COMPOSE_DEV) exec django python manage.py flush --noinput

dj-openapi: ## Generate OpenAPI specs (admin & volunteer) into ./api/
	$(DJ_RUN_NO_DEPS) -e DJANGO_SETTINGS_MODULE=mow.settings.prod django python manage.py generate_openapi

dj-restart: ## Restart only the django service (dev)
	$(DOCKER_COMPOSE_DEV) restart --no-deps django

# django ruff (scoped to /app)

.PHONY: dj-lint dj-lint-fix dj-lint-unsafe dj-lint-diff dj-format dj-format-check dj-imports dj-ruff-version

dj-lint: ## Lint the django code (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --config /ruff/pyproject.toml

dj-lint-fix: ## Lint + safe autofix (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --fix --config /ruff/pyproject.toml

dj-lint-unsafe: ## Lint + include unsafe/semantic fixes (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --fix --unsafe-fixes \
		--config /ruff/pyproject.toml

dj-lint-diff: ## Show lint diff without changing files (ruff) (CI-friendly)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --diff --config /ruff/pyproject.toml

dj-format: ## Format the django code (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff format /app --config /ruff/pyproject.toml

dj-format-check: ## Check formatting without changing files (CI-friendly)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app \
		django ruff format /app --check --config /ruff/pyproject.toml

dj-imports: ## Only sort/clean imports (isort-in-ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --select I --fix \
		--config /ruff/pyproject.toml

dj-ruff-version: ## Print Ruff version inside the django container
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps django ruff --version

# django-extensions

# Defaults you can override: e.g. `make dj-ext-runserver-plus HOST=0.0.0.0 PORT=8001`
HOST ?= 0.0.0.0
PORT ?= 8000
CERT_FILE ?=  # e.g. certs/dev.pem (optional)

.PHONY: dj-ext-shell-plus dj-ext-runserver-plus dj-ext-show-urls dj-ext-show-host-urls \
        dj-ext-sqldiff dj-ext-reset-db dj-ext-export-emails dj-ext-create-command dj-ext-show-template-tags \
        dj-ext-sync-s3 dj-ext-notes dj-ext-validate-templates dj-ext-print-settings dj-ext-test-email

dj-ext-shell-plus: ## Open enhanced Django shell (shell_plus) (dev only) [exec]
	$(DOCKER_COMPOSE_DEV) exec django python manage.py shell_plus

dj-ext-runserver-plus: ## Run Werkzeug dev server with debugger/HTTPS (runserver_plus) (dev only) [exec]
	@if [ -n "$(CERT_FILE)" ]; then \
		$(DOCKER_COMPOSE_DEV) exec django python manage.py runserver_plus $(HOST):$(PORT) --cert-file $(CERT_FILE); \
	else \
		$(DOCKER_COMPOSE_DEV) exec django python manage.py runserver_plus $(HOST):$(PORT); \
	fi

dj-ext-show-urls: ## List all URL patterns (show_urls) (one-off)
	$(DJ_RUN_NO_DEPS) django python manage.py show_urls

dj-ext-show-host-urls: ## List URLs for all hosts defined in PORTAL_HOSTS (one-off)
	$(DJ_RUN_NO_DEPS) django python manage.py show_host_urls

dj-ext-sqldiff: ## Compare models vs DB schema (sqldiff) (one-off; starts DB)
	$(DOCKER_COMPOSE_DEV) up -d postgres
	$(DOCKER_COMPOSE_DEV) run --rm django python manage.py sqldiff

dj-ext-reset-db: ## Drop & recreate DB (reset_db) — DANGEROUS in dev (one-off; starts DB)
	@read -p "This will DROP and recreate the dev database. Continue? [y/N] " ans; \
	if [ "$$ans" = "y" ] || [ "$$ans" = "Y" ]; then \
		$(DOCKER_COMPOSE_DEV) up -d postgres && \
		$(DOCKER_COMPOSE_DEV) run --rm django python manage.py reset_db --noinput; \
	else \
		echo "Aborted."; \
	fi

dj-ext-export-emails: ## Export user emails (export_emails) (one-off; starts DB) [run]
	$(DOCKER_COMPOSE_DEV) up -d postgres
	$(DOCKER_COMPOSE_DEV) run --rm django python manage.py export_emails

# Usage: make dj-ext-create-command NAME=my_command
NAME ?=
dj-ext-create-command: ## Scaffold a custom management command (create_command) (one-off) [run]
	@if [ -z "$(NAME)" ]; then \
		echo "Please provide NAME=<command_name>"; exit 2; \
	fi
	$(DJ_RUN_NO_DEPS) django python manage.py create_command $(NAME)

dj-ext-show-template-tags: ## List available template tags/filters (one-off) [run]
	$(DJ_RUN_NO_DEPS) django python manage.py show_template_tags

dj-ext-notes: ## Show TODO/FIXME/XXX comments in repo (notes) (one-off) [run]
	$(DJ_RUN_NO_DEPS) django python manage.py notes

dj-ext-validate-templates: ## Check templates for syntax/missing vars (one-off) [run]
	$(DJ_RUN_NO_DEPS) django python manage.py validate_templates

dj-ext-print-settings: ## Print effective Django settings (one-off) [run]
	$(DJ_RUN_NO_DEPS) django python manage.py print_settings

dj-ext-test-email: ## Send a test email from django for Mailpit to catch
	$(DOCKER_COMPOSE_DEV) exec django python manage.py shell -c "from django.core.mail import send_mail; send_mail('Test Email','This is a test email from Django.','from@example.com',['to@example.com'],fail_silently=False)"

# django-extensions: graph_models → ../graph-models

# Usage:
#   make dj-ext-graph-models-dot                   # all apps → ../graph-models/django_models.dot
#   make dj-ext-graph-models-json APP=accounts     # one app  → ../graph-models/django_models.json
#   make dj-ext-graph-models-png BASENAME=admin    # all apps → ../graph-models/admin.png
#
# Notes:
# - OUTDIR is *relative to /app in the container*. "../graph-models" means parent of your django src.
# - Requires: pydotplus (python) + graphviz (OS; for PNG).

APP ?=
OUTDIR ?= ../graph-models
BASENAME ?= django_models

DOT := $(OUTDIR)/$(BASENAME).dot
JSON := $(OUTDIR)/$(BASENAME).json
PNG := $(OUTDIR)/$(BASENAME).png

.PHONY: dj-ext-graph-models-dot dj-ext-graph-models-json dj-ext-graph-models-png

dj-ext-graph-models-dot: ## DOT text graph to ../graph-models (one-off)
	$(DJ_RUN_NO_DEPS) django \
		sh -c 'mkdir -p "$(OUTDIR)"; \
		if [ -z "$(APP)" ]; then \
			python manage.py graph_models --all-applications --group-models --pydot -o "$(DOT)"; \
		else \
			python manage.py graph_models "$(APP)" --pydot -o "$(DOT)"; \
		fi; \
		echo "📄 Wrote $(DOT)"'

dj-ext-graph-models-json: ## JSON model graph to ../graph-models (one-off)
	$(DJ_RUN_NO_DEPS) django \
		sh -c 'mkdir -p "$(OUTDIR)"; \
		if [ -z "$(APP)" ]; then \
			python manage.py graph_models --all-applications --group-models --json -o "$(JSON)"; \
		else \
			python manage.py graph_models "$(APP)" --json -o "$(JSON)"; \
		fi; \
		echo "📄 Wrote $(JSON)"'

dj-ext-graph-models-png: ## PNG via Graphviz `dot` to ../graph-models (one-off)
	$(DJ_RUN_NO_DEPS) django \
		sh -c 'mkdir -p "$(OUTDIR)"; \
		TMP=$$(mktemp /tmp/graph.XXXXXX.dot); \
		if [ -z "$(APP)" ]; then \
			python manage.py graph_models --all-applications --group-models --pydot -o "$$TMP"; \
		else \
			python manage.py graph_models "$(APP)" --pydot -o "$$TMP"; \
		fi; \
		dot -Tpng "$$TMP" -o "$(PNG)"; \
		echo "🖼️  Wrote $(PNG)"'

# dependencies (pip / pip-tools)

.PHONY: deps-help deps-where deps-compile-base deps-compile-dev deps-compile-prod deps-compile-all \
        deps-update-all deps-upgrade deps-sync-dev deps-sync-prod deps-outdated deps-check \
        deps-add deps-remove

deps-help: ## Show helper usage for dependency commands
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py -h

deps-where: ## Show important paths used by the helper
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py where

deps-compile-base: ## Compile base.in → base.txt (pin)
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py compile base

deps-compile-dev: ## Compile dev.in → dev.txt (pin)
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py compile dev

deps-compile-prod: ## Compile prod.in → prod.txt (pin)
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py compile prod

deps-compile-all: ## Compile all: base/dev/prod (pin)
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py compile --all

deps-update-all: ## Upgrade everything to latest and re-pin (base/dev/prod)
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py compile --all --upgrade

# Usage: make deps-upgrade PKG="Django requests"
PKG ?=
deps-upgrade: ## Upgrade one or more packages across base/dev/prod, then re-pin (--upgrade-package)
	@if [ -z "$(PKG)" ]; then echo "Provide PKG=\"pkg1 pkg2 ...\""; exit 2; fi
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py compile --all --upgrade-package $(PKG)

deps-sync-dev: ## Pip-sync to dev.txt exactly
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py sync dev

deps-sync-prod: ## Pip-sync to prod.txt exactly
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py sync prod

deps-outdated: ## Show outdated packages (in the container's current env)
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py outdated

deps-check: ## Run 'pip check' for dependency conflicts
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py check

# Usage: make deps-add FILE=dev.in PKG="django-debug-toolbar"
FILE ?=
deps-add: ## Append a package to an .in file (does NOT compile automatically)
	@if [ -z "$(FILE)" ] || [ -z "$(PKG)" ]; then echo "Usage: make deps-add FILE=dev.in PKG=packagename[extras]"; exit 2; fi
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py add --file $(FILE) --package $(PKG)

# Usage: make deps-remove FILE=dev.in PKG="django-debug-toolbar"
deps-remove: ## Remove a package line from an .in file (does NOT compile automatically)
	@if [ -z "$(FILE)" ] || [ -z "$(PKG)" ]; then echo "Usage: make deps-remove FILE=dev.in PKG=packagename"; exit 2; fi
	$(DJ_RUN_NO_DEPS) django python /tools/piptools_helper.py remove --file $(FILE) --package $(PKG)

# mk-docs

.PHONY: mk-build

mk-build: ## Trigger a manual mkdocs build
	curl -sS -X POST -H "Authorization: Bearer ${DOCS_BUILD_TOKEN}" http://localhost:8001/build

# open all sites

.PHONY: open-all

SITES = \
	http://localhost \
	http://portal.localhost \
	http://admin.localhost \
	http://developer.localhost \
	http://api.developer.localhost \
	http://grafana.localhost \
	http://prometheus.localhost \
	http://localhost:5050 \
	http://localhost:8025 \
	http://admin.localhost/dj-admin

open-all: ## Open all local dev endpoints in Safari (macOS only)
	@echo "🌐 Opening local endpoints in Safari..."
	@for site in $(SITES); do \
		echo "→ $$site"; \
		open -a "Safari" "$$site"; \
	done

# file tree - useful for llm context

.PHONY: tree

# Use bash for array handling in recipes
SHELL := /bin/bash

TREE_DIR ?= .
TREE_OUT ?= mow_backend_file_tree.txt
IGNORE   ?= .git .DS_Store collected-static   # space-separated patterns

tree: ## Generate a file tree to $(TREE_OUT), e.g. make tree TREE_OUT=$HOME/Downloads/mow_backend_file_tree.txt
	@DIR="$(TREE_DIR)"; OUT="$(TREE_OUT)"; cmd="find \"$$DIR\""; for pattern in $(IGNORE); do case "$$pattern" in */) cmd="$$cmd -path '*/$${pattern%/}' -prune -o";; .*) cmd="$$cmd -name '$$pattern' -prune -o";; *) cmd="$$cmd -name '*$$pattern*' -prune -o";; esac; done; cmd="$$cmd -type f -print -o -type d -print"; eval "$$cmd" | sort | sed -e 's;[^/]*/;|   ;g;s;|   \([^|]\);+--- \1;' > "$$OUT"; echo "📄 Wrote $$OUT"

# context - useful for llm context

.PHONY: context

context: ## Usage: make ctx <set_name>
	@./context.sh $(filter-out $@,$(MAKECMDGOALS))

# prevent "No rule to make target" errors for the extra args
%:
	@:
