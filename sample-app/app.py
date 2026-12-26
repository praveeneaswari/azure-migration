"""
sample-app — reference microservice for the Azure migration package.

Demonstrates:
  - /healthz + /readyz probes (wired into AKS/ACA/App Service checks)
  - structured JSON logging (ships to Log Analytics via diagnostics)
  - OpenTelemetry/App Insights connection via env var (no secrets in code)
  - no hardcoded credentials — config comes from env / Key Vault references

Run locally:  python app.py
Test:          pytest tests/
"""

import json
import logging
import os
import time
from typing import Any

from flask import Flask, jsonify, render_template, request

app = Flask(__name__)

# Structured logging — stdout is scraped by Container Apps / AKS / App Service
logging.basicConfig(
    level=os.environ.get("LOG_LEVEL", "INFO"),
    format="%(asctime)s %(levelname)s %(name)s %(message)s",
)
logger = logging.getLogger("sample-app")

START_TIME = time.time()

# Config from environment only (Key Vault references inject these at deploy —
# never commit values, docs/05 §1 secrets control)
APP_ENV = os.environ.get("APP_ENV", "dev")
APP_VERSION = os.environ.get("APP_VERSION", "0.0.0")
CONNECTION_STRING = os.environ.get("APPINSIGHTS_CONNECTIONSTRING", "")


@app.route("/")
def index() -> Any:
    """Animated landing page — self-contained CSS/JS, no external assets."""
    return render_template("index.html", env=APP_ENV, version=APP_VERSION)


@app.route("/healthz")
def healthz() -> Any:
    """Liveness — process is up."""
    return jsonify({"status": "ok", "env": APP_ENV, "version": APP_VERSION})


@app.route("/readyz")
def readyz() -> Any:
    """Readiness — dependencies reachable. Extend with DB/cache checks."""
    checks = {
        "app_insights_configured": bool(CONNECTION_STRING),
        "uptime_seconds": round(time.time() - START_TIME, 1),
    }
    status = "ready"
    code = 200
    # Fail readiness if required config is missing in prod
    if APP_ENV == "prod" and not CONNECTION_STRING:
        status = "not-ready"
        code = 503
    return jsonify({"status": status, "checks": checks}), code


@app.route("/api/v1/items", methods=["GET"])
def list_items() -> Any:
    """Example business endpoint — input is never interpolated into a query."""
    limit = request.args.get("limit", default=10, type=int)
    limit = max(1, min(limit, 100))  # bounded input
    items = [{"id": i, "name": f"item-{i}"} for i in range(1, limit + 1)]
    logger.info("list_items", extra={"limit": limit, "count": len(items)})
    return jsonify({"items": items, "count": len(items)})


@app.route("/api/v1/items/<int:item_id>", methods=["GET"])
def get_item(item_id: int) -> Any:
    if item_id < 1:
        return jsonify({"error": "invalid id"}), 400
    return jsonify({"id": item_id, "name": f"item-{item_id}"})


@app.errorhandler(404)
def not_found(_e: Any) -> Any:
    return jsonify({"error": "not found"}), 404


@app.errorhandler(500)
def server_error(_e: Any) -> Any:
    # Never leak stack traces to clients (docs/05 §1 information disclosure)
    logger.exception("unhandled error")
    return jsonify({"error": "internal error"}), 500


def main() -> None:
    port = int(os.environ.get("PORT", "8080"))
    logger.info(
        "starting sample-app",
        extra={"env": APP_ENV, "version": APP_VERSION, "port": port},
    )
    app.run(host="0.0.0.0", port=port)


if __name__ == "__main__":
    main()
