# Multi-stage Dockerfile for Django application
# Supports both development and production builds

# Base stage with common dependencies
FROM python:3.13.0-slim-bookworm AS base

# Set environment variables
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# Install system dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    # Required for WeasyPrint \
    libpango-1.0-0 \
    libpangocairo-1.0-0 \
    libgdk-pixbuf2.0-0 \
    libffi-dev \
    shared-mime-info \
    # Required for Pillow
    libjpeg-dev \
    zlib1g-dev \
    # Required for psychopg
    libpq5 \
    # Required for health checks
    curl \
    && rm -rf /var/lib/apt/lists/*

# Create app directory and user
RUN useradd -m -u 1000 appuser && \
    mkdir -p /app && \
    mkdir -p /srv/collected-static && \
    mkdir -p /srv/media && \
    chown -R appuser:appuser /app && \
    chown -R appuser:appuser /srv/collected-static && \
    chown -R appuser:appuser /srv/media

WORKDIR /app

# Development stage
FROM base AS development

# Install additional dev dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    postgresql-client \
    libpq-dev \
    pkg-config \
    gcc \
    g++ \
    make \
    git \
    # Required for django-extensions graph_models \
    graphviz \
    && rm -rf /var/lib/apt/lists/*

COPY --chown=appuser:appuser ./piptools_helper.py /tools/piptools_helper.py
COPY --chown=appuser:appuser ./src/requirements /app/requirements

# Install development dependencies
RUN pip install --upgrade pip && \
    pip install -r /app/requirements/dev.txt

# Copy only the app (ensure .dockerignore excludes secrets)
COPY --chown=appuser:appuser ./src /app/

# Make entrypoint executable
RUN chmod +x /app/entrypoint.sh

USER appuser

# Production stage
FROM base AS production

# Install additional prod dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    # Required for psycopg[c]
    libpq-dev \
    gcc \
    && rm -rf /var/lib/apt/lists/*

COPY --chown=appuser:appuser ./piptools_helper.py /tools/piptools_helper.py
COPY --chown=appuser:appuser ./src/requirements /app/requirements

# Install development dependencies
RUN pip install --upgrade pip && \
    pip install -r /app/requirements/prod.txt

# Remove ONLY build dependencies, keep runtime libraries
RUN apt-get purge -y gcc libpq-dev \
    && apt-get autoremove -y \
    && rm -rf /var/lib/apt/lists/*

# Now copy the rest of the app (ensure .dockerignore excludes secrets)
COPY --chown=appuser:appuser ./src /app/

# Make entrypoint executable
RUN chmod +x /app/entrypoint.sh

USER appuser
