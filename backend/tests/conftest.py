import json
import sqlite3

import pytest
from werkzeug.security import generate_password_hash

from app import create_app
from app.db import init_db

PASSWORD = "contraseña-de-prueba"
JPEG = b"\xff\xd8\xff\xe0" + b"0" * 200


def make_organizador(tmp_path, password=PASSWORD):
    org = tmp_path / "organizador"
    org.mkdir(exist_ok=True)
    con = sqlite3.connect(org / "organizador.db")
    con.execute("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    con.execute("INSERT OR REPLACE INTO settings VALUES ('password_hash', ?)", (generate_password_hash(password),))
    con.commit(); con.close()
    (org / "gemini_api_key").write_text("clave-falsa\n")
    return org


@pytest.fixture
def app(tmp_path, monkeypatch):
    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    org = make_organizador(tmp_path)
    application = create_app({"TESTING": True, "SECRET_KEY": "x",
                              "ORGANIZADOR_DB": str(org / "organizador.db"), "ORGANIZADOR_DATA_DIR": str(org)})
    application.config["DATABASE"] = str(tmp_path / "nutrilin.db")
    application.config["PHOTO_DIR"] = str(tmp_path / "fotos")
    (tmp_path / "fotos").mkdir()
    with application.app_context():
        init_db()
    application.tmp = tmp_path
    return application


@pytest.fixture
def client(app):
    return app.test_client()


@pytest.fixture
def token(client):
    r = client.post("/api/v1/session", json={"password": PASSWORD, "device_name": "Prueba"})
    assert r.status_code == 200, r.json
    return r.json["token"]


@pytest.fixture
def auth(token):
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def gemini(monkeypatch):
    """Simula Gemini: devuelve la respuesta encolada y registra lo enviado."""
    from app import ai
    calls, replies = [], []

    def fake_post(url, headers, payload, timeout=60):
        calls.append({"url": url, "headers": headers, "payload": payload})
        reply = replies.pop(0) if replies else {"title": "Tacos", "kind": "comida", "confidence": "alta", "question": "",
                                                 "items": [{"name": "Taco", "portion": "3 piezas", "kcal": 450,
                                                            "protein_g": 20, "carbs_g": 45, "fat_g": 18}]}
        if isinstance(reply, Exception):
            raise reply
        text = reply if isinstance(reply, str) else json.dumps(reply)
        return {"candidates": [{"content": {"parts": [{"text": text}]}}],
                "usageMetadata": {"promptTokenCount": 300, "candidatesTokenCount": 80}}

    monkeypatch.setattr(ai, "_post", fake_post)
    monkeypatch.setattr(ai.time, "sleep", lambda s: None)
    return {"calls": calls, "replies": replies}


def entry(**kw):
    base = {"uid": "registro-0001", "kind": "comida", "title": "Chilaquiles verdes", "date": "2026-09-28",
            "time": "09:15", "kcal": 650, "protein_g": 22, "carbs_g": 70, "fat_g": 30, "source": "texto"}
    base.update(kw)
    return base
