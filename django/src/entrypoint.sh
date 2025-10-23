#!/usr/bin/env sh
set -eu

echo "[entrypoint] starting: $0 $*" >&2

MODE="${1:-prod}"  # default to prod if not provided

echo "[entrypoint] MODE=$MODE" >&2

case "$MODE" in
  dev)
    export GUNICORN_CONFIG="${GUNICORN_CONFIG:-gunicorn.dev.py}"    # dev config
    export DJANGO_MIGRATE_FLAGS="${DJANGO_MIGRATE_FLAGS:-}"         # e.g., ""
    python manage.py migrate "${DJANGO_MIGRATE_FLAGS}"              # always migrate in dev for convenience
    python manage.py collectstatic --noinput                        # always collect static in dev for convenience
    # Create the first admin if none exists; prints the link in DEBUG
    python manage.py bootstrap_admin
    ;;

  prod)
    export GUNICORN_CONFIG="${GUNICORN_CONFIG:-gunicorn.prod.py}"   # prod config
        echo "Validating production environment..."
    python - <<'PY'
from mow.env import validate_production_environment
validate_production_environment()
print("✔ Environment validation passed.")
PY
    ;;

  *)
    echo "Unknown mode: $MODE (expected 'dev' or 'prod')" >&2
    exit 64
    ;;
esac

exec opentelemetry-instrument gunicorn -c "$GUNICORN_CONFIG" mow.wsgi:application
