"""Small local teaching application; schema is initialized by PostgreSQL."""

import os
import socket

import psycopg
from flask import Flask, request

app = Flask(__name__)


def connect():
    return psycopg.connect(
        host=os.getenv("DB_HOST", "postgres"),
        dbname="lab", user="lab", password=os.environ["DB_PASSWORD"],
        connect_timeout=3,
    )


@app.get("/")
def index():
    return {"hostname": socket.gethostname()}


@app.get("/health")
def health():
    # Keep liveness independent of database outages.
    return {"status": "healthy"}


@app.get("/ready")
def ready():
    if os.getenv("DB_HOST"):
        with connect() as conn:
            conn.execute("SELECT id FROM records LIMIT 1")
    return {"status": "ready"}


@app.errorhandler(psycopg.Error)
def database_unavailable(error):
    app.logger.warning("Database unavailable: %s", type(error).__name__)
    return {"error": "database unavailable"}, 503


@app.route("/records", methods=["GET", "POST"])
def records():
    if request.method == "POST":
        body = request.get_json()
        message = body.get("message") if isinstance(body, dict) else None
        if not isinstance(message, str) or not 1 <= len(message.strip()) <= 1024:
            return {"error": "message must contain 1 to 1024 characters"}, 400
        with connect() as conn:
            conn.execute("INSERT INTO records (message) VALUES (%s)", (message,))
        return {"status": "saved"}, 201
    with connect() as conn:
        rows = conn.execute("SELECT id, message FROM records ORDER BY id").fetchall()
    return [{"id": row[0], "message": row[1]} for row in rows]
