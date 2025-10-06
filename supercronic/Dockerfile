# Multi-architecture Dockerfile for Supercronic
# Supports both AMD64 (local development) and ARM64 (AWS EC2 t4g)

FROM alpine:3.22.1

# Install dependencies
RUN apk add --no-cache \
    curl \
    ca-certificates \
    tzdata \
    postgresql-client \
    python3 \
    py3-requests \
    bash \
    jq \
    procps

# --- Supercronic (v0.2.35) with SHA-256 verification ---
ARG TARGETARCH
ARG SUPERCRONIC_VERSION=v0.2.35

# Precomputed SHA256 for v0.2.35 (no "sha256:" prefix)
ARG SC_SHA256_AMD64=cb52c9175467dd71569d998c14ec91d3527dc023d700d6fe18f5b9345daea492
ARG SC_SHA256_386=c6caf6c0e7022c2c60defda058d180fbaefe819faf611fe2589347c8f824a8ae
ARG SC_SHA256_ARM=abdb068cca5159eae081e81d4c44fd635a2d27cd91bfcc8683e94a298e7d43a1
ARG SC_SHA256_ARM64=e1adc78369b22de22428528936bb9ef34784b62d30673f3b3b97d35a084d5c52

RUN set -eux; \
  case "$TARGETARCH" in \
    amd64) ARCH="linux-amd64"; SHA256="$SC_SHA256_AMD64" ;; \
    386)   ARCH="linux-386";   SHA256="$SC_SHA256_386"   ;; \
    arm)   ARCH="linux-arm";   SHA256="$SC_SHA256_ARM"   ;; \
    arm64) ARCH="linux-arm64"; SHA256="$SC_SHA256_ARM64" ;; \
    *) echo "Unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
  esac; \
  URL="https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-${ARCH}"; \
  curl -fsSLo /tmp/supercronic "$URL"; \
  echo "${SHA256}  /tmp/supercronic" | sha256sum -c -; \
  install -m 0755 /tmp/supercronic /usr/local/bin/supercronic; \
  rm -f /tmp/supercronic

# Create a non-root user to run cron jobs
RUN adduser -D -s /bin/sh cronuser

# Copy the crontab into the image (root-owned, readable)
COPY crontab /etc/crontab
RUN chown root:root /etc/crontab && chmod 0644 /etc/crontab

# Create directories for scripts and logs
RUN mkdir -p /scripts /var/log/cron && \
    chown -R cronuser:cronuser /scripts /var/log/cron

# (Optional) Bake scripts; in dev you can bind-mount /scripts instead
COPY --chown=cronuser:cronuser scripts/ /scripts/
RUN chmod +x /scripts/*.sh 2>/dev/null || true

WORKDIR /
USER cronuser

HEALTHCHECK --interval=30s --timeout=5s --retries=3 --start-period=10s \
  CMD ["pgrep", "-x", "supercronic"]

CMD ["/usr/local/bin/supercronic", "/etc/crontab"]
