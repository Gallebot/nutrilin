"""Llena una base de DESARROLLO con 90 días de datos ficticios para revisar la web y las gráficas.

Uso:  NUTRILIN_DATA_DIR=/tmp/nutrilin-demo NUTRILIN_NEW_PASSWORD=demo-demo-demo python manage.py set-password
      NUTRILIN_DATA_DIR=/tmp/nutrilin-demo python tools/demo_data.py
Nunca lo ejecutes contra la base real.
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app import create_app  # noqa: E402
from app.db import get_db, init_db  # noqa: E402
from app.demo_seed import seed  # noqa: E402


def main():
    app = create_app()
    if app.config["DEMO_MODE"]:
        raise SystemExit("El modo demo ya genera sus datos autom\u00e1ticamente.")
    with app.app_context():
        init_db()
        with get_db():
            seed()
    print("Datos de demostración listos en", app.config["DATABASE"])


if __name__ == "__main__":
    main()
