"""Unit tests — same tests run locally (make test) and in CI (docs/04 §9)."""

import sys
import os

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from app import app  # noqa: E402


def client():
    app.config["TESTING"] = True
    return app.test_client()


def test_index_returns_html():
    c = client()
    res = c.get("/")
    assert res.status_code == 200
    assert res.content_type.startswith("text/html")
    assert b"sample-app" in res.data


def test_healthz_returns_200():
    c = client()
    res = c.get("/healthz")
    assert res.status_code == 200
    assert res.get_json()["status"] == "ok"


def test_readyz_returns_200():
    c = client()
    res = c.get("/readyz")
    assert res.status_code == 200
    assert res.get_json()["status"] in ("ready", "not-ready")


def test_list_items_bounded():
    c = client()
    res = c.get("/api/v1/items?limit=5")
    assert res.status_code == 200
    assert res.get_json()["count"] == 5


def test_list_items_limit_clamped():
    c = client()
    res = c.get("/api/v1/items?limit=9999")
    assert res.get_json()["count"] == 100  # clamped, no unbounded work


def test_get_item_valid():
    c = client()
    res = c.get("/api/v1/items/42")
    assert res.status_code == 200
    assert res.get_json()["id"] == 42


def test_get_item_invalid_returns_400():
    c = client()
    res = c.get("/api/v1/items/0")
    assert res.status_code == 400


def test_unknown_route_returns_json_404():
    c = client()
    res = c.get("/nope")
    assert res.status_code == 404
    assert "error" in res.get_json()
