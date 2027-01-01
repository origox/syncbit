# Build stage: Install dependencies
FROM python:3.14-alpine@sha256:9d944bbbe74e157fd2489f44c5217fdf29c5edde90a11f1a99626570ae0ce193 AS builder

# Install build dependencies
RUN apk add --no-cache \
    gcc \
    musl-dev \
    libffi-dev

WORKDIR /build

# Copy dependency files
COPY requirements.txt ./

# Install Python dependencies into an isolated prefix, so the runtime stage
# can copy them without hard-coding the Python version in a site-packages path.
# Upgrade pip, wheel, setuptools to address known CVEs before installing deps
RUN pip install --no-cache-dir --upgrade "pip>=26.1" "wheel>=0.46.2" "setuptools>=82.0.1" && \
    pip install --no-cache-dir --prefix=/install -r requirements.txt


# Runtime stage: Minimal production image. CI rebuilds this stage without cache
# (no-cache-filters in the workflows), so keep the name in sync.
FROM python:3.14-alpine@sha256:9d944bbbe74e157fd2489f44c5217fdf29c5edde90a11f1a99626570ae0ce193 AS runtime

# Install runtime dependencies only, then upgrade every alpine package so
# security fixes published after the base image was built are picked up
RUN apk add --no-cache \
    libffi \
    ca-certificates && \
    apk upgrade --no-cache

# Create non-root user
RUN addgroup -g 1000 syncbit && \
    adduser -D -u 1000 -G syncbit syncbit

# Set up directories
WORKDIR /app

# Create data directory with proper permissions
RUN mkdir -p /app/data && \
    chown -R syncbit:syncbit /app/data

# Create secrets mount point (ESO will mount secrets here in K8s)
RUN mkdir -p /run/secrets && \
    chown -R syncbit:syncbit /run/secrets

# Copy Python packages (and their console scripts) from builder
COPY --from=builder /install /usr/local

# Remove pip from the runtime image. The app never installs packages at
# runtime, and pip's own CVEs (e.g. CVE-2025-8869, CVE-2026-3219,
# CVE-2026-6357) would otherwise need chasing on every release. pip also
# ships an SBOM declaring its vendored setuptools 70.3.0, which Trivy flags
# as CVE-2025-47273 even in the latest pip.
RUN python -m pip uninstall -y pip

# Copy application code
COPY --chown=syncbit:syncbit src/ /app/src/
COPY --chown=syncbit:syncbit main.py /app/
COPY --chown=syncbit:syncbit pyproject.toml /app/

# Switch to non-root user
USER syncbit

# Set Python path
ENV PYTHONPATH=/app
ENV PYTHONUNBUFFERED=1

# Default data directory (can be overridden)
ENV DATA_DIR=/app/data

# Health check - verify imports work
HEALTHCHECK --interval=30s --timeout=10s --start-period=5s --retries=3 \
    CMD python -c "from src.config import Config; Config.validate()" || exit 1

# Run the application
ENTRYPOINT ["python", "main.py"]
CMD []
