"""A tiny web app used to show a complete deployment pipeline.

It counts page visits in PostgreSQL, so the demo covers the most common
client setup: a web app plus a database, behind a reverse proxy.
"""

import os
from contextlib import asynccontextmanager
from html import escape
from typing import Protocol

import psycopg
from fastapi import FastAPI
from fastapi.responses import HTMLResponse, JSONResponse


class Store(Protocol):
    """Where visits are counted. Tests swap in a fake, so they need no database."""

    def setup(self) -> None: ...

    def increment(self) -> int: ...

    def ping(self) -> None: ...


class PostgresStore:
    def __init__(self, url: str) -> None:
        self.url = url

    def setup(self) -> None:
        with psycopg.connect(self.url) as conn:
            conn.execute(
                "CREATE TABLE IF NOT EXISTS visits (id int PRIMARY KEY, count bigint NOT NULL)"
            )
            conn.execute("INSERT INTO visits VALUES (1, 0) ON CONFLICT (id) DO NOTHING")

    def increment(self) -> int:
        with psycopg.connect(self.url) as conn:
            row = conn.execute(
                "UPDATE visits SET count = count + 1 WHERE id = 1 RETURNING count"
            ).fetchone()
            return row[0]

    def ping(self) -> None:
        with psycopg.connect(self.url, connect_timeout=2) as conn:
            conn.execute("SELECT 1")


def create_app(store: Store | None = None) -> FastAPI:
    """Build the app. In the container, uvicorn calls this with no arguments."""
    if store is None:
        store = PostgresStore(os.environ["DATABASE_URL"])
    version = os.environ.get("APP_VERSION", "dev")

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        store.setup()  # creates the table on first start
        yield

    app = FastAPI(title="Deploy demo", lifespan=lifespan)

    @app.get("/", response_class=HTMLResponse)
    def home() -> str:
        return PAGE.format(visits=store.increment(), version=escape(version))

    @app.get("/health")
    def health() -> JSONResponse:
        """Checked by Docker, the deploy script and uptime monitors."""
        try:
            store.ping()
        except Exception:
            return JSONResponse({"status": "error", "version": version}, status_code=503)
        return JSONResponse({"status": "ok", "version": version})

    return app


PAGE = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Deploy demo</title>
  <style>
    body {{ font-family: system-ui, sans-serif; max-width: 34rem; margin: 4rem auto;
            padding: 0 1rem; color: #1f2933; line-height: 1.5; }}
    .card {{ border: 1px solid #d9e2ec; border-radius: 12px; padding: 1.5rem 2rem; }}
    .visits {{ font-size: 3rem; font-weight: 700; margin: 0; }}
    code {{ background: #f0f4f8; padding: 0.1rem 0.4rem; border-radius: 4px; }}
  </style>
</head>
<body>
  <div class="card">
    <h1>It works</h1>
    <p>This page comes from a Docker container behind Nginx,
       deployed automatically by GitHub Actions.</p>
    <p class="visits" id="visits">{visits}</p>
    <p>visits so far, counted in PostgreSQL</p>
    <p>Version: <code>{version}</code></p>
  </div>
</body>
</html>
"""
