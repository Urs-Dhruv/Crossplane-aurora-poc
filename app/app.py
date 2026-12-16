"""
Sample "notes" app for the Aurora-via-Crossplane POC.

Reads DB connection settings from environment variables (filled from the
Secrets Crossplane writes) and exposes a tiny JSON API:

  GET  /healthz          -> {"status": "ok"}            (no DB call)
  GET  /dbcheck          -> {"db": "ok", "version": ...}
  GET  /notes            -> [{"id":1,"text":"hello","created_at":"..."}]
  POST /notes  {"text":"hello"}  -> {"id":1,"text":"hello"}

Uses only the standard library + psycopg 3. Retries connections for up to
DB_CONNECT_RETRY_SECONDS because a paused Aurora Serverless v2 database
takes ~15 s to wake up.
"""
import json
import logging
import os
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("notes-app")

DB = {
    "host": os.environ["DB_HOST"],
    "port": int(os.environ.get("DB_PORT", "5432")),
    "user": os.environ.get("DB_USER", "pgadmin"),
    "password": os.environ["DB_PASSWORD"],
    "dbname": os.environ.get("DB_NAME", "postgres"),
    "sslmode": os.environ.get("DB_SSLMODE", "require"),  # Aurora PG 16 forces SSL
    "connect_timeout": 10,
}
RETRY_SECONDS = int(os.environ.get("DB_CONNECT_RETRY_SECONDS", "60"))
PORT = int(os.environ.get("APP_PORT", "8080"))


def connect():
    """Open a connection, retrying while the database wakes from auto-pause."""
    deadline = time.monotonic() + RETRY_SECONDS
    attempt = 0
    while True:
        attempt += 1
        try:
            return psycopg.connect(**DB)
        except psycopg.OperationalError as exc:
            if time.monotonic() >= deadline:
                raise
            log.warning("DB connect attempt %d failed (%s); retrying in 3s", attempt, exc)
            time.sleep(3)


def init_schema():
    with connect() as conn:
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS notes (
                id         SERIAL PRIMARY KEY,
                text       TEXT NOT NULL,
                created_at TIMESTAMPTZ NOT NULL DEFAULT now()
            )
            """
        )
    log.info("Schema ready on %s:%s/%s", DB["host"], DB["port"], DB["dbname"])


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body):
        data = json.dumps(body, default=str).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        try:
            if self.path == "/healthz":
                return self._send(200, {"status": "ok"})
            if self.path == "/dbcheck":
                with connect() as conn:
                    version = conn.execute("SELECT version()").fetchone()[0]
                return self._send(200, {"db": "ok", "version": version})
            if self.path == "/notes":
                with connect() as conn:
                    rows = conn.execute(
                        "SELECT id, text, created_at FROM notes ORDER BY id"
                    ).fetchall()
                return self._send(
                    200, [{"id": r[0], "text": r[1], "created_at": r[2]} for r in rows]
                )
            return self._send(404, {"error": "not found"})
        except Exception as exc:  # keep the POC simple: report errors as JSON
            log.exception("GET %s failed", self.path)
            return self._send(500, {"error": str(exc)})

    def do_POST(self):
        if self.path != "/notes":
            return self._send(404, {"error": "not found"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
            payload = json.loads(self.rfile.read(length) or b"{}")
            text = str(payload.get("text", "")).strip()
            if not text:
                return self._send(400, {"error": "field 'text' is required"})
            with connect() as conn:
                note_id = conn.execute(
                    "INSERT INTO notes (text) VALUES (%s) RETURNING id", (text,)
                ).fetchone()[0]
            return self._send(201, {"id": note_id, "text": text})
        except json.JSONDecodeError:
            return self._send(400, {"error": "body must be JSON"})
        except Exception as exc:
            log.exception("POST /notes failed")
            return self._send(500, {"error": str(exc)})

    def log_message(self, fmt, *args):
        log.info("%s %s", self.address_string(), fmt % args)


if __name__ == "__main__":
    init_schema()
    log.info("Listening on :%d", PORT)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
