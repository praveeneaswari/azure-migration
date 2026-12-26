# Dockerfile — hardened by default (docs/05 §1 build gate)
# Trivy gate fails on HIGH/CRITICAL CVEs and on DS002 (root user).
# Build: DOCKER_BUILDKIT=1 docker build -t <acr>/sample-app:<git-sha> .

# Pinned multi-arch digest for python:3.12-alpine3.23.
# Refresh with: docker buildx imagetools inspect python:3.12-alpine3.23
FROM python:3.12-alpine3.23@sha256:9a7b46da82fe49a9118e0aa7e35ac3b831aa53ad4f4ebf3e16654732bc958a62 AS base

# Non-root from the start (Kyverno also enforces runAsNonRoot)
RUN apk upgrade --no-cache \
    && addgroup -S -g 10001 app \
    && adduser -S -D -H -u 10001 -G app -s /sbin/nologin app

WORKDIR /app

# Dependencies first (layer caching)
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .
COPY templates/ templates/

USER 10001:10001

ENV PORT=8080 \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

EXPOSE 8080

# Gunicorn: bounded workers, no shell, health on /healthz
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--workers", "2", "--threads", "4", "--timeout", "30", "app:app"]

# Health check for VMSS / container platform probes
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD python -c "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=3).status==200 else 1)"
