FROM python:3.13.0-slim-bookworm

# System deps
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    ca-certificates \
    tini \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Python deps
COPY ./requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

# App code
COPY ./app /app

# Non-root user (adjust uid:gid = 1000 to match your host if needed)
RUN useradd -u 1000 -m builder
USER builder

ENV PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

# The app listens on 8001 internally (no host port published)
EXPOSE 8001

ENTRYPOINT ["/usr/bin/tini","--"]
CMD ["uvicorn","main:app","--host","0.0.0.0","--port","8001"]
