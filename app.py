"""Small web application for the container security lab."""

import socket

from flask import Flask

app = Flask(__name__)


@app.get("/")
def index():
    return {"hostname": socket.gethostname()}


@app.get("/health")
def health():
    return {"status": "healthy"}


@app.get("/ready")
def ready():
    return {"status": "ready"}
