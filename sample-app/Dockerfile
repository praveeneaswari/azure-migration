# Dockerfile — hardened by default (docs/05 §1 build gate)
# Trivy gate fails on HIGH/CRITICAL CVEs and on DS002 (root user).
# Build: DOCKER_BUILDKIT=1 docker build -t <acr>/sample-app:<git-sha> .

# Pinned digest for python:3.12-slim (multi-arch index).
# Resolved 2026-12-06 from registry-1.docker.io — image version
# 3.12.16-slim-trixie, built 2026-11-24.
# Refresh with: docker buildx imagetools inspect python:3.12-slim
FROM python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016 AS base

# Non-root from the start (Kyverno also enforces runAsNonRoot)
RUN groupadd --gid 10001 app \
    && useradd --uid 10001 --gid app --shell /usr/sbin/nologin app

WORKDIR /app

# Dependencies first (layer caching)
COPY requirements.txt .
RUN pip install --no-cache-dir --require-hashes=false -r requirements.txt

COPY app.py .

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
