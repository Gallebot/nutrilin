import io
import re
import sys
from datetime import timedelta
from threading import Event
from types import SimpleNamespace

import pytest

from app import ai, create_app, dates, demo, photos
from app.db import get_db, get_setting
from conftest import JPEG, make_organizador
from manage import main


@pytest.fixture
def demo_app(tmp_path, monkeypatch):
    local = tmp_path / "personal"
    local.mkdir()
    (local / "nutrilin.db").write_text("Base personal ficticia")
    (local / "gemini_api_key").write_text("clave-local-ficticia")
    org = make_organizador(tmp_path)
    monkeypatch.setenv("DEMO_MODE", "1")
    monkeypatch.delenv("DEMO_USERNAME", raising=False)
    monkeypatch.delenv("DEMO_PASSWORD", raising=False)
    monkeypatch.delenv("GEMINI_API_KEY", raising=False)
    monkeypatch.setenv("NUTRILIN_DATA_DIR", str(local))
    monkeypatch.setenv("NUTRILIN_ORGANIZADOR_DB", str(org / "organizador.db"))
    monkeypatch.setenv("NUTRILIN_ORGANIZADOR_DATA_DIR", str(org))
    return create_app({"TESTING": True, "SESSION_COOKIE_SECURE": False})


def csrf(client, path, base_url=None):
    page = client.get(path, base_url=base_url)
    assert page.status_code == 200
    return re.search(rb'name="csrf" value="([^"]+)"', page.data)[1].decode()


def login(client, user="demo", password="demo1234", base_url=None):
    return client.post("/login", base_url=base_url, data={
        "csrf": csrf(client, "/login", base_url),
        "username": user,
        "password": password,
    })


def test_demo_startup_and_web(demo_app):
    assert demo_app.config["ORGANIZADOR_DB"] is None
    assert demo_app.config["ORGANIZADOR_DATA_DIR"] is None
    with demo_app.app_context():
        db = get_db()
        assert get_setting("username") == "demo"
        assert {row[0] for row in db.execute("SELECT DISTINCT kind FROM entries")} == {"comida", "alcohol", "agua"}
        oldest, latest, n = db.execute("SELECT MIN(date), MAX(date), COUNT(DISTINCT date) FROM entries").fetchone()
        assert n == 90
        assert latest == dates.today().isoformat()
        assert oldest == (dates.today() - timedelta(days=89)).isoformat()
        assert tuple(db.execute("SELECT COUNT(steps), COUNT(sleep_min), COUNT(weight_kg) FROM health_days").fetchone()) == (90, 90, 23)

    client = demo_app.test_client()
    assert client.get("/api/v1/health").json["ok"] is True
    page = client.get("/login").get_data(as_text=True)
    assert "<code>demo</code>" in page and "<code>demo1234</code>" in page
    assert login(client, user="otro").status_code == 200
    assert login(client, password="incorrecta").status_code == 200
    assert login(client).status_code == 302
    for path in ("/", "/resumen?periodo=year", "/salud", "/asistente"):
        page = client.get(path)
        assert page.status_code == 200
        assert "Demo con datos ficticios; se reinicia periódicamente" in page.get_data(as_text=True)
    assert b"chart.umd.js" in client.get("/resumen").data


def test_demo_credentials_override_and_https_security(demo_app, monkeypatch):
    monkeypatch.setenv("DEMO_USERNAME", "visitante")
    monkeypatch.setenv("DEMO_PASSWORD", "publica-ficticia")
    app = create_app({"TESTING": True, "SESSION_COOKIE_SECURE": True})
    client = app.test_client()
    base_url = "https://demo.example"
    page = client.get("/login", base_url=base_url)
    assert b"<code>visitante</code>" in page.data and b"<code>publica-ficticia</code>" in page.data
    assert "frame-ancestors 'none'" in page.headers["Content-Security-Policy"]
    assert page.headers["X-Frame-Options"] == "DENY"
    cookie = page.headers["Set-Cookie"]
    assert "Secure" in cookie and "HttpOnly" in cookie and "SameSite=Lax" in cookie
    assert "Partitioned" not in cookie
    assert login(client, "visitante", "publica-ficticia", base_url=base_url).status_code == 302


@pytest.mark.parametrize(("port_env", "expected_port"), [(None, 7860), ("10000", 10000)])
def test_demo_run_port(monkeypatch, port_env, expected_port):
    monkeypatch.setenv("DEMO_MODE", "1")
    monkeypatch.delenv("NUTRILIN_PORT", raising=False)
    monkeypatch.delenv("PORT", raising=False)
    if port_env is not None:
        monkeypatch.setenv("PORT", port_env)
        monkeypatch.setenv("NUTRILIN_PORT", "9999")

    ports = []
    server = SimpleNamespace(serve=lambda app, *, host, port, threads: ports.append(port))
    monkeypatch.setitem(sys.modules, "waitress", server)

    assert main(["manage.py", "run"]) == 0
    assert ports == [expected_port]


def test_demo_periodic_reset_replaces_data_and_invalidates_session(demo_app, monkeypatch):
    client = demo_app.test_client()
    assert login(client).status_code == 302
    reset_done = Event()
    original_reset = demo.reset

    def observe_reset(app):
        original_reset(app)
        reset_done.set()

    assert demo.RESET_SECONDS == 6 * 3600
    monkeypatch.setattr(demo, "RESET_SECONDS", 0.01)
    monkeypatch.setattr(demo, "reset", observe_reset)
    with demo_app.app_context():
        previous = demo.storage_dir()
        photo_id, _ = photos.save(JPEG)
        with get_db() as db:
            db.execute("DELETE FROM entries")
        with demo.schedule_resets(demo_app):
            assert reset_done.wait(5)
        assert previous.exists()
        assert photos.load(photo_id) == (JPEG, "image/jpeg")
        assert get_db().execute("SELECT COUNT(*) FROM entries").fetchone()[0] == 0

    assert not previous.exists()
    with demo_app.app_context():
        assert photos.load(photo_id) is None
        assert get_db().execute("SELECT COUNT(DISTINCT date) FROM entries").fetchone()[0] == 90
    assert client.get("/").status_code == 302
    with create_app().app_context():
        assert demo.storage_dir() != previous
        assert get_db().execute("SELECT COUNT(DISTINCT date) FROM entries").fetchone()[0] == 90


@pytest.mark.parametrize("command", ["set-password", "backup"])
def test_demo_admin_actions_blocked(demo_app, tmp_path, command):
    destination = tmp_path / "backup"
    with pytest.raises(SystemExit, match="desactivada en la demo"):
        main(["manage.py", command, str(destination)])
    assert not destination.exists()
    assert (tmp_path / "personal" / "nutrilin.db").read_text() == "Base personal ficticia"


def test_demo_app_token_works_and_csv_blocked(demo_app):
    client = demo_app.test_client()
    assert client.post("/api/v1/session", json={"password": "incorrecta"}).status_code == 401
    token = client.post("/api/v1/session", json={"password": "demo1234", "device_name": "iPhone"})
    assert token.status_code in (200, 201)
    summary = client.get("/api/v1/summary?period=day", headers={"Authorization": "Bearer " + token.json["token"]})
    assert summary.status_code == 200
    assert login(client).status_code == 302
    csv = client.get("/exportar")
    assert csv.status_code == 403 and "desactivadas en la demo" in csv.get_data(as_text=True)


def test_simulated_ai_estimates_saves_and_answers_without_network(demo_app, gemini):
    client = demo_app.test_client()
    assert login(client).status_code == 302
    token = csrf(client, "/")
    food = client.post("/estimar", data={"csrf": token, "text": "3 tacos", "meal": "cena",
                                        "photo": (io.BytesIO(JPEG), "ficticia.jpg")})
    assert food.status_code == 200 and b"simulado" in food.data
    form = {name.decode(): value.decode() for name, value in
            re.findall(rb'<input type="hidden" name="([a-z_]+)" value="([^"]*)"', food.data)}
    with demo_app.app_context():
        assert ai.estimate(text="3 tacos") == ai.estimate(text="3 tacos")
        proposal = ai.estimate(text="3 tacos")
        assert proposal["kcal"] > ai.estimate(text="1 taco")["kcal"]
        assert ai.estimate(text="2 cervezas")["kcal"] == 300
    form.update(title="Tacos ficticios", kcal=proposal["kcal"], meal="cena", time="21:00", items="")
    assert client.post("/guardar", data=form).status_code == 302
    assert b"Tacos ficticios" in client.get("/").data
    for question in ("¿Cómo dormí esta semana?", "¿Cuánta agua tomé hoy?"):
        assert client.post("/asistente", data={"csrf": token, "question": question}).status_code == 302
    page = client.get("/asistente").get_data(as_text=True)
    assert "IA simulada" in page and "h de sueño en promedio por día" in page and "L de agua" in page
    assert gemini["calls"] == []


def test_demo_prefers_gemini_secret(demo_app, monkeypatch, gemini):
    monkeypatch.setenv("GEMINI_API_KEY", "clave-ficticia-de-gemini")
    gemini["replies"][:] = [
        {"title": "Tacos", "kind": "comida", "items": [{"name": "Taco", "kcal": 165}]},
        "Resumen ficticio de Gemini.",
    ]
    with demo_app.app_context():
        assert ai.estimate(text="un taco")["ai_model"] != ai.SIMULATED_MODEL
        assert ai.ask("¿Qué comí hoy?")[0] == "Resumen ficticio de Gemini."
    assert [c["headers"]["x-goog-api-key"] for c in gemini["calls"]] == ["clave-ficticia-de-gemini"] * 2
