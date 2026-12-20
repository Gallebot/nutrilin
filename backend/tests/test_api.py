import sqlite3
import time
import urllib.error

from werkzeug.security import generate_password_hash

from conftest import JPEG, PASSWORD, entry


def test_health_is_public(client):
    assert client.get("/api/v1/health").json["app"] == "nutrilin"


def test_requires_token(client):
    r = client.get("/api/v1/entries")
    assert r.status_code == 401 and r.json["error"]["code"] == "unauthorized"


def test_login_uses_organizador_password(client):
    assert client.post("/api/v1/session", json={"password": "otra"}).json["error"]["code"] == "invalid_credentials"
    assert client.post("/api/v1/session", json={"password": PASSWORD}).status_code == 200


def test_login_rate_limit(client):
    for _ in range(5):
        client.post("/api/v1/session", json={"password": "mala"})
    r = client.post("/api/v1/session", json={"password": PASSWORD})
    assert r.status_code == 429


def test_password_change_in_organizador_revokes_tokens(app, client, auth):
    assert client.get("/api/v1/entries", headers=auth).status_code == 200
    con = sqlite3.connect(app.config["ORGANIZADOR_DB"])
    con.execute("UPDATE settings SET value=? WHERE key='password_hash'", (generate_password_hash("nueva-contraseña"),))
    con.commit(); con.close()
    assert client.get("/api/v1/entries", headers=auth).status_code == 401


def test_logout_revokes(client, auth):
    assert client.delete("/api/v1/session", headers=auth).status_code == 200
    assert client.get("/api/v1/entries", headers=auth).status_code == 401


def test_create_is_idempotent_and_listed(client, auth):
    r1 = client.post("/api/v1/entries", json=entry(), headers=auth)
    r2 = client.post("/api/v1/entries", json=entry(), headers=auth)
    assert r1.status_code == 201 and r2.status_code == 200
    assert r1.json["meal"] == "desayuno"  # deducido por la hora
    items = client.get("/api/v1/entries?date=2026-09-28", headers=auth).json["items"]
    assert len(items) == 1 and items[0]["kcal"] == 650 and items[0]["protein_g"] == 22


def test_validation(client, auth):
    r = client.post("/api/v1/entries", json=entry(kcal=-5), headers=auth)
    assert r.status_code == 422
    r = client.post("/api/v1/entries", json=entry(kind="alcohol"), headers=auth)  # sin número de bebidas
    assert r.status_code == 422
    r = client.post("/api/v1/entries", json=entry(extra=1), headers=auth)
    assert r.json["error"]["code"] == "unknown_fields"


def test_water_has_no_kcal(client, auth):
    r = client.post("/api/v1/entries", json={"uid": "agua-000001", "kind": "agua", "title": "Agua", "date": "2026-09-28",
                                              "time": "10:00", "water_ml": 500, "kcal": 99}, headers=auth)
    assert r.status_code == 201 and r.json["kcal"] == 0 and r.json["water_ml"] == 500


def test_update_with_revision_and_conflict(client, auth):
    client.post("/api/v1/entries", json=entry(), headers=auth)
    r = client.patch("/api/v1/entries/registro-0001", json={"kcal": 500}, headers={**auth, "If-Match": '"1"'})
    assert r.status_code == 200 and r.json["kcal"] == 500 and r.json["revision"] == 2
    assert r.json["title"] == "Chilaquiles verdes"  # cambio parcial
    stale = client.patch("/api/v1/entries/registro-0001", json={"kcal": 400}, headers={**auth, "If-Match": '"1"'})
    assert stale.status_code == 409


def test_delete_and_sync_cursor(client, auth):
    client.post("/api/v1/entries", json=entry(), headers=auth)
    client.post("/api/v1/entries", json=entry(uid="registro-0002", time="14:00"), headers=auth)
    first = client.get("/api/v1/entries?since=0", headers=auth).json
    assert [i["uid"] for i in first["items"]] == ["registro-0001", "registro-0002"]
    client.delete("/api/v1/entries/registro-0001", headers=auth)
    changes = client.get(f"/api/v1/entries?since={first['cursor']}", headers=auth).json
    assert len(changes["items"]) == 1 and changes["items"][0]["deleted"] is True
    assert [i["uid"] for i in client.get("/api/v1/entries?date=2026-09-28", headers=auth).json["items"]] == ["registro-0002"]
    assert client.delete("/api/v1/entries/registro-0001", headers=auth).status_code == 200  # dos veces no falla


def test_estimate_known_drink_skips_gemini(client, auth, gemini):
    r = client.post("/api/v1/estimate", json={"text": "2 mojitos"}, headers=auth)
    assert r.status_code == 200
    assert r.json["kind"] == "alcohol" and r.json["drinks"] == 2 and r.json["kcal"] == 440
    assert gemini["calls"] == []


def test_estimate_text_uses_lite_model_first(client, auth, gemini):
    r = client.post("/api/v1/estimate", json={"text": "3 tacos de pastor", "meal": "cena"}, headers=auth)
    assert r.status_code == 200 and r.json["kcal"] == 450 and r.json["meal"] == "cena"
    assert "flash-lite" in gemini["calls"][0]["url"]
    assert gemini["calls"][0]["headers"]["x-goog-api-key"] == "clave-falsa"  # clave leída de Organizador
    status = client.get("/api/v1/status", headers=auth).json
    assert status["ai_usage_today"]["requests"] == 1 and status["ai_usage_today"]["prompt_tokens"] == 300


def test_estimate_photo(client, auth, gemini):
    gemini["replies"].append({"title": "Sushi empanizado", "kind": "comida", "confidence": "media", "question": "",
                              "items": [{"name": "Rollo empanizado", "portion": "10 piezas", "kcal": 780,
                                         "protein_g": 25, "carbs_g": 90, "fat_g": 35},
                                        {"name": "Salsa de anguila", "portion": "2 cdas", "kcal": 80,
                                         "protein_g": 0, "carbs_g": 18, "fat_g": 0}]})
    r = client.post("/api/v1/estimate", data={"photo": (__import__("io").BytesIO(JPEG), "x.jpg"), "text": "sushi"},
                    headers=auth, content_type="multipart/form-data")
    assert r.status_code == 200, r.json
    assert r.json["kcal"] == 860 and r.json["carbs_g"] == 108 and r.json["photo_id"]
    parts = gemini["calls"][0]["payload"]["contents"][0]["parts"]
    assert parts[0]["inline_data"]["mime_type"] == "image/jpeg"
    assert "flash-lite" not in gemini["calls"][0]["url"]  # con foto se usa el modelo con mejor visión
    # Guardar enlaza la foto; se puede descargar
    saved = client.post("/api/v1/entries", json={**entry(uid="sushi-000001"), **{k: r.json[k] for k in ("title", "kcal", "items")},
                                                  "photo_id": r.json["photo_id"], "source": "foto"}, headers=auth)
    assert saved.json["photo_id"] == r.json["photo_id"]
    assert client.get(f"/api/v1/photos/{r.json['photo_id']}", headers=auth).data == JPEG


def test_estimate_quick_answers(client, auth, gemini):
    gemini["replies"].append({"title": "Tacos", "kind": "comida", "confidence": "baja",
                              "question": "¿Las tortillas eran de maíz o de harina?",
                              "answers": ["De maíz", "De harina", "De maíz", " ", "Una respuesta demasiado larga para un botón"],
                              "items": [{"name": "Taco", "portion": "3 piezas", "kcal": 450,
                                         "protein_g": 20, "carbs_g": 45, "fat_g": 18}]})
    r = client.post("/api/v1/estimate", json={"text": "3 tacos"}, headers=auth)
    assert r.json["answers"] == ["De maíz", "De harina", "Una respuesta demasiado larga"]
    # Sin pregunta no hay respuestas rápidas, aunque el modelo las mande.
    gemini["replies"].append({"title": "Tacos", "kind": "comida", "confidence": "alta", "question": "", "answers": ["Sí"],
                              "items": []})
    assert client.post("/api/v1/estimate", json={"text": "3 tacos"}, headers=auth).json["answers"] == []
    assert client.post("/api/v1/estimate", json={"text": "2 mojitos"}, headers=auth).json["answers"] == []


def test_estimate_rejects_non_image(client, auth, gemini):
    r = client.post("/api/v1/estimate", data={"photo": (__import__("io").BytesIO(b"%PDF-1.4"), "x.jpg")},
                    headers=auth, content_type="multipart/form-data")
    assert r.status_code == 422 and gemini["calls"] == []


def test_gemini_fallback_and_errors(client, auth, gemini):
    err = urllib.error.HTTPError("u", 429, "limit", {}, None)
    gemini["replies"].extend([err])  # el primer modelo agota cuota; el de respaldo responde
    r = client.post("/api/v1/estimate", json={"text": "pozole"}, headers=auth)
    assert r.status_code == 200 and len(gemini["calls"]) == 2
    gemini["replies"].extend([urllib.error.HTTPError("u", 401, "x", {}, None)])
    r = client.post("/api/v1/estimate", json={"text": "pozole"}, headers=auth)
    assert r.status_code == 502 and "clave" in r.json["error"]["message"]


def test_photo_purge(app, client, auth, gemini):
    r = client.post("/api/v1/estimate", data={"photo": (__import__("io").BytesIO(JPEG), "x.jpg")},
                    headers=auth, content_type="multipart/form-data")
    pid = r.json["photo_id"]
    from app import photos
    with app.app_context():
        assert photos.purge(now=time.time() + 23 * 3600) == 0
        assert photos.purge(now=time.time() + 25 * 3600) == 1
    assert client.get(f"/api/v1/photos/{pid}", headers=auth).status_code == 404
    assert list((app.tmp / "fotos").iterdir()) == []


def test_health_and_summaries(client, auth):
    client.post("/api/v1/entries", json=entry(), headers=auth)
    client.post("/api/v1/entries", json=entry(uid="cerveza-0001", kind="alcohol", title="Cerveza", drinks=2, kcal=300,
                                              time="20:00", protein_g=None, carbs_g=None, fat_g=None), headers=auth)
    r = client.put("/api/v1/health/days", json={"days": [
        {"date": "2026-09-28", "steps": 8000, "active_kcal": 500, "basal_kcal": 1700, "sleep_min": 420, "weight_kg": 80.5},
        {"date": "2026-09-22", "weight_kg": 81.2}]}, headers=auth)
    assert r.json["saved"] == 2
    day = client.get("/api/v1/summary?period=day&date=2026-09-28", headers=auth).json
    assert day["totals"]["kcal"] == 950 and day["totals"]["alcohol_kcal"] == 300 and day["totals"]["drinks"] == 2
    assert day["health"]["burned_kcal"] == 2200 and day["health"]["balance_kcal"] == 950 - 2200
    week = client.get("/api/v1/summary?period=week&date=2026-09-28", headers=auth).json
    assert week["start"] == "2026-09-28" and len(week["series"]) == 7 and week["alcohol_days"] == 1
    month = client.get("/api/v1/summary?period=month&date=2026-09-10", headers=auth).json
    assert month["health"]["weight_change_kg"] == -0.7 and month["by_meal"]["desayuno"] == 650
    year = client.get("/api/v1/summary?period=year&date=2026-01-01", headers=auth).json
    assert len(year["series"]) == 12 and year["series"][8]["kcal"] == 950 and year["series"][8]["alcohol_days"] == 1
    assert client.put("/api/v1/health/days", json={"days": [{"date": "x"}]}, headers=auth).status_code == 422


def test_frequent(client, auth):
    for i in range(3):
        client.post("/api/v1/entries", json=entry(uid=f"frecuente-{i:04d}", date=f"2026-09-2{i}"), headers=auth)
    items = client.get("/api/v1/frequent", headers=auth).json["items"]
    assert items[0]["title"] == "Chilaquiles verdes" and items[0]["times"] == 3


def test_assistant_sends_compact_context(client, auth, gemini):
    client.post("/api/v1/entries", json=entry(date=__import__("app.dates", fromlist=["x"]).today().isoformat()), headers=auth)
    gemini["replies"].append("Hoy llevas unas 650 kcal.")
    r = client.post("/api/v1/assistant", json={"question": "¿Qué tanto comí hoy?"}, headers=auth)
    assert r.json["answer"] == "Hoy llevas unas 650 kcal."
    text = gemini["calls"][0]["payload"]["contents"][-1]["parts"][0]["text"]
    assert "Chilaquiles verdes" in text and "flash-lite" in gemini["calls"][0]["url"]


def test_reads_organizador_wal_database_read_only(tmp_path):
    """En Docker la carpeta de Organizador se monta :ro mientras Organizador tiene la base abierta en modo WAL."""
    import os

    from werkzeug.security import check_password_hash

    from app import create_app, organizador
    org = tmp_path / "org"
    org.mkdir()
    db = org / "organizador.db"
    con = sqlite3.connect(db)
    con.execute("PRAGMA journal_mode=WAL")
    con.execute("CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT)")
    con.execute("INSERT INTO settings VALUES ('password_hash', ?)", (generate_password_hash("en-wal-pendiente"),))
    con.commit()  # queda en el -wal: Organizador sigue abierto
    files = [db, org / "organizador.db-wal", org / "organizador.db-shm"]
    try:
        for f in files:
            os.chmod(f, 0o444)
        os.chmod(org, 0o555)
        app = create_app({"TESTING": True, "SECRET_KEY": "x", "ORGANIZADOR_DB": str(db),
                          "DATABASE": str(tmp_path / "n.db"), "PHOTO_DIR": str(tmp_path)})
        with app.app_context():
            assert check_password_hash(organizador.password_hash(), "en-wal-pendiente")
    finally:
        os.chmod(org, 0o755)
        for f in files:
            os.chmod(f, 0o644)
        con.close()


def test_status_publishes_meal_schedule(client, auth):
    """El iPhone usa estos horarios; deben coincidir con la regla del servidor para cada hora del día."""
    from app.entries import meal_for_time
    schedule = client.get("/api/v1/status", headers=auth).json["meal_schedule"]
    assert schedule["fallback"] == "colacion"
    for hour in range(24):
        hit = next((w["meal"] for w in schedule["windows"] if w["start_hour"] <= hour < w["end_hour"]), schedule["fallback"])
        assert hit == meal_for_time(f"{hour:02d}:30"), hour
