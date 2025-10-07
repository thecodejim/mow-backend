# Load .env file if it exists
ifneq (,$(wildcard .env))
  include .env
  export $(shell sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' .env)
endif

# TODO: test all commands

# For trust caddy cert macos
CADDY_CONT ?= mow-backend-caddy-1
CA_PATH = /data/caddy/pki/authorities/local/root.crt
CA_LOCAL = caddy-local-root.crt

DOCKER_COMPOSE_DEV := docker compose -f docker-compose.base.yml -f docker-compose.dev.yml
DOCKER_COMPOSE_PROD := docker compose -f docker-compose.base.yml -f docker-compose.prod.yml

.PHONY: help dj_secret caddy-hash-password env prod-env build prod-build up up-detach restart rebuild ps logs down stop kill clean caddy-mac-trust dj-test-health-internal dj-test-health-external dj-test-health-denied dj-shell dj-load-test-data dj-test dj-coverage dj-coverage-html dj-coverage-annotate dj-ci-test dj-makemigrations dj-migrate dj-createsuperuser dj-collectstatic dj-flush dj-openapi dj-lint dj-lint-fix dj-lint-unsafe dj-lint-diff dj-format dj-format-check dj-imports dj-ruff-version mk-build

help: ## Show this help message
	@echo 'Usage: make [command]'
	@echo ''
	@echo 'Available commands:'
	@grep -hE '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	| awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-30s\033[0m %s\n", $$1, $$2}'

dj-secret: ## Generate a new 50 char django secret key using the container's python
	$(DOCKER_COMPOSE_DEV) exec django python generate_django_secret_key.py

caddy-hash-password: ## Generate a bcrypt hash for a password using Caddy
	@$(DOCKER_COMPOSE_DEV) exec -it caddy caddy hash-password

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

caddy-mac-trust: ## Copy caddy root cert into macos keychain (mac only)
	@docker cp $(CADDY_CONT):$(CA_PATH) $(CA_LOCAL)
	@sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain $(CA_LOCAL)
	@echo "✅ Trusted Caddy local CA on macOS"

dj-print-env: ## Prints the environment variables for a running django container (dev only)
	$(DOCKER_COMPOSE_DEV) exec django env

dj-test-health-internal: ## Test django health check from internal IP
	$(DOCKER_COMPOSE_DEV) exec django curl -v http://localhost:8000/health/

dj-test-health-external: ## Test django health check with token
	curl -v -H "X-Health-Token: ${HEALTH_CHECK_TOKEN}" https://admin.localhost/health/

dj-test-health-denied: ## Test that django health check is properly denied
	curl -v https://admin.localhost/health/ || echo "Expected 403"

dj-shell: ## Open shell in django container (dev only)
	$(DOCKER_COMPOSE_DEV) exec django bash

# TODO: create test data and test
dj-load-test-data: ## Searches for and loads the contents of the named fixture into the django database (dev only)
	$(DOCKER_COMPOSE_DEV) exec django python manage.py loaddata /test-data/dj_test_data.json

dj-test: ## Run django tests (dev only)
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" \
		-e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django python manage.py test --keepdb

dj-coverage: ## Run tests with coverage (console; uses .coveragerc)
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" -w /app \
		-e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django sh -c "coverage erase && coverage run manage.py test && coverage report"

dj-coverage-html: ## Generate HTML coverage report at django/src/htmlcov/index.html
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" -w /app \
		-e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django sh -c "coverage erase && coverage run manage.py test && coverage html && echo 'Open ./django/src/htmlcov/index.html'"

dj-coverage-annotate: ## Write annotated files to django/src/cov_annotated/
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" -w /app \
		-e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django sh -c "coverage erase && coverage run manage.py test && coverage annotate -d cov_annotated && echo 'See ./django/src/cov_annotated/'"

dj-ci-test: ## Run django tests with ci-friendly args (no TTY, explicit exit on failures)
	$(DOCKER_COMPOSE_DEV) up -d postgres redis
	$(DOCKER_COMPOSE_DEV) run -T --rm --no-deps --entrypoint "" \
		-e DJANGO_SETTINGS_MODULE=mow.settings.test \
		django python manage.py test

dj-makemigrations: ## Create new django migrations (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm django python manage.py makemigrations

dj-migrate: ## Run django migrations (dev only)
	$(DOCKER_COMPOSE_DEV) exec django python manage.py migrate

dj-createsuperuser: ## Create django superuser (dev only)
	$(DOCKER_COMPOSE_DEV) exec django python manage.py createsuperuser

dj-collectstatic: ## Collect django static files (dev only)
	$(DOCKER_COMPOSE_DEV) exec django python manage.py collectstatic --noinput

dj-flush: ## Flushes the django database (removes all records) (dev only) Warning: all data will be deleted from the database!
	$(DOCKER_COMPOSE_DEV) exec django python manage.py flush --noinput

# TODO: pass in prod settings?
dj-openapi: ## Generate OpenAPI specs (admin & volunteer) into ./api/
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --entrypoint "" \
		-e DJANGO_SETTINGS_MODULE=mow.settings.dev \
		django python manage.py generate_openapi

# --- Ruff (scoped to /app) ---------------------------------------------------

dj-lint: ## Lint the django code (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app \
		django ruff check /app --config /ruff/pyproject.toml

dj-lint-fix: ## Lint + safe autofix (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --fix --config /ruff/pyproject.toml

dj-lint-unsafe: ## Lint + include unsafe/semantic fixes (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --fix --unsafe-fixes \
		--config /ruff/pyproject.toml

dj-lint-diff: ## Show lint diff without changing files (ruff) (CI-friendly)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --diff --config /ruff/pyproject.toml

dj-format: ## Format the django code (ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app \
		django ruff format /app --config /ruff/pyproject.toml

dj-format-check: ## Check formatting without changing files (CI-friendly)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app \
		django ruff format /app --check --config /ruff/pyproject.toml

dj-imports: ## Only sort/clean imports (isort-in-ruff) (dev only)
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps --workdir /app django ruff check /app --select I --fix \
		--config /ruff/pyproject.toml

dj-ruff-version: ## Print Ruff version inside the django container
	$(DOCKER_COMPOSE_DEV) run --rm --no-deps django ruff --version

mk-build: ## Trigger a manual mkdocs build
	curl -sS -X POST -H "Authorization: Bearer ${DOCS_BUILD_TOKEN}" http://localhost:8001/build
