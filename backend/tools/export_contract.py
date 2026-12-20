"""Genera los ejemplos JSON que usan las pruebas de Swift (ios/Tests/NutrilinCoreTests/Fixtures) con el backend real.

Uso (desde Nutrilin/):  backend/.venv/bin/python backend/tools/export_contract.py
"""
import json
import sqlite3
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "backend"))

from werkzeug.security import generate_password_hash  # noqa: E402

from app import create_app  # noqa: E402
from app.db import init_db  # noqa: E402

OUT = ROOT / "ios" / "Tests" / "NutrilinCoreTests" / "Fixtures"


def main():
    tmp = Path(tempfile.mkdtemp())
    org = tmp / "org.db"
    con = sqlite3.connect(org)
    con.execute("CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT)")
    con.execute("INSERT INTO settings VALUES ('password_hash', ?)", (generate_password_hash("contrato-contrato"),))
    con.commit(); con.close()
    app = create_app({"TESTING": True, "SECRET_KEY": "x", "ORGANIZADOR_DB": str(org), "DATABASE": str(tmp / "n.db"),
                      "PHOTO_DIR": str(tmp)})
    with app.app_context():
        init_db()
    c = app.test_client()
    token = c.post("/api/v1/session", json={"password": "contrato-contrato"}).json["token"]
    h = {"Authorization": f"Bearer {token}"}
    base = {"date": "2026-09-28", "source": "texto"}
    c.post("/api/v1/entries", headers=h, json={**base, "uid": "contrato-0001", "kind": "comida", "title": "Chilaquiles verdes",
                                                "time": "09:15", "kcal": 650, "protein_g": 22, "carbs_g": 70, "fat_g": 30,
                                                "items": [{"name": "Chilaquiles", "portion": "1 plato", "kcal": 650}]})
    c.post("/api/v1/entries", headers=h, json={**base, "uid": "contrato-0002", "kind": "alcohol", "title": "Cerveza",
                                                "time": "20:00", "kcal": 300, "drinks": 2})
    c.post("/api/v1/entries", headers=h, json={**base, "uid": "contrato-0003", "kind": "agua", "title": "Agua",
                                                "time": "11:00", "water_ml": 500})
    c.post("/api/v1/entries", headers=h, json={**base, "uid": "contrato-0004", "kind": "comida", "title": "Borrado",
                                                "time": "13:00", "kcal": 100})
    c.delete("/api/v1/entries/contrato-0004", headers=h)
    c.put("/api/v1/health/days", headers=h, json={"days": [{"date": "2026-09-28", "steps": 8000, "active_kcal": 500,
                                                            "basal_kcal": 1700, "sleep_min": 420, "weight_kg": 80.5}]})
    OUT.mkdir(parents=True, exist_ok=True)
    outputs = {
        "summary_day": c.get("/api/v1/summary?period=day&date=2026-09-28", headers=h).json,
        "summary_year": c.get("/api/v1/summary?period=year&date=2026-09-28", headers=h).json,
        "proposal_drink": c.post("/api/v1/estimate", headers=h, json={"text": "2 mojitos"}).json,
        "changes": c.get("/api/v1/entries?since=0", headers=h).json,
        "status": c.get("/api/v1/status", headers=h).json,
    }
    for name, data in outputs.items():
        (OUT / f"{name}.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
        print(OUT / f"{name}.json")


if __name__ == "__main__":
    main()
