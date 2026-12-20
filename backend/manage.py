"""Administración: python manage.py {init-db|set-password|run|backup|purge-photos}"""
import getpass
import os
import sqlite3
import sys
from contextlib import nullcontext
from datetime import datetime
from pathlib import Path

from werkzeug.security import generate_password_hash

from app import create_app
from app.db import get_db, init_db, set_setting


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    app = create_app()
    is_demo = app.config["DEMO_MODE"]
    if is_demo and cmd in ("set-password", "backup", "init-db", "purge-photos"):
        raise SystemExit("Esta acción de administración está desactivada en la demo.")
    if cmd == "init-db":
        with app.app_context():
            init_db()
        print("Base de datos lista:", app.config["DATABASE"])
    elif cmd == "set-password":
        # Solo para desarrollo o si Nutrilin corre sin Organizador. En producción la contraseña es la de Organizador.
        pw = os.environ.get("NUTRILIN_NEW_PASSWORD") or getpass.getpass("Nueva contraseña (mín. 10 caracteres): ")
        if len(pw) < 10:
            raise SystemExit("La contraseña debe tener al menos 10 caracteres.")
        if not os.environ.get("NUTRILIN_NEW_PASSWORD") and pw != getpass.getpass("Repetir: "):
            raise SystemExit("No coinciden.")
        with app.app_context():
            init_db()
            with get_db():
                set_setting("password_hash", generate_password_hash(pw))
        print("Contraseña local actualizada.", "(Ojo: NUTRILIN_ORGANIZADOR_DB está configurado; se usa la de Organizador.)"
              if app.config["ORGANIZADOR_DB"] else "")
    elif cmd == "run":
        from waitress import serve
        if is_demo:
            from app.demo import schedule_resets

            port = int(os.environ.get("PORT") or os.environ.get("NUTRILIN_PORT", "7860"))
            resets = schedule_resets(app)
        else:
            with app.app_context():
                init_db()
            port = int(os.environ.get("NUTRILIN_PORT", "8420"))
            resets = nullcontext()
        host = os.environ.get("NUTRILIN_HOST", "127.0.0.1")
        print(f"Escuchando en http://{host}:{port}")
        with resets:
            serve(app, host=host, port=port, threads=4)
    elif cmd == "backup":
        dest = Path(argv[2] if len(argv) > 2 else Path(app.config["DATA_DIR"]) / "backups")
        dest.mkdir(parents=True, exist_ok=True)
        out = dest / f"nutrilin-{datetime.now():%Y%m%d-%H%M%S}.db"
        src, dst = sqlite3.connect(app.config["DATABASE"]), sqlite3.connect(out)
        with dst:
            src.backup(dst)  # copia consistente aunque la app esté en uso
        src.close(); dst.close()
        print("Respaldo:", out)
    elif cmd == "purge-photos":
        from app.photos import purge
        with app.app_context():
            init_db()
            print("Fotos borradas:", purge())
    else:
        print(__doc__)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
