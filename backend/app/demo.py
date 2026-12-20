"""Base y archivos efímeros para la cuenta pública de demostración."""
import os
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event, Thread

from flask import current_app, g
from werkzeug.security import generate_password_hash

from .db import get_db, init_db, set_setting
from .demo_seed import seed

RESET_SECONDS = 6 * 3600


def configure(app):
    app.config.update(
        DEMO_USERNAME=os.environ.get("DEMO_USERNAME") or "demo",
        DEMO_PASSWORD=os.environ.get("DEMO_PASSWORD") or "demo1234",
        ORGANIZADOR_DB=None,
        ORGANIZADOR_DATA_DIR=None,
    )
    reset(app)


def storage_dir():
    # Conserva la base y las fotos de la misma generación hasta cerrar la petición.
    if "demo_storage" not in g:
        g.demo_storage = current_app.extensions["demo_storage"]
    return Path(g.demo_storage.name)


def reset(app):
    with app.app_context():
        g.demo_storage = TemporaryDirectory(prefix="nutrilin-demo-")
        (storage_dir() / "fotos").mkdir()
        init_db()
        with get_db():
            seed()
            set_setting("username", app.config["DEMO_USERNAME"])
            set_setting("password_hash", generate_password_hash(app.config["DEMO_PASSWORD"]))
        app.extensions["demo_storage"] = g.demo_storage
    app.logger.info("Base de demostración inicializada.")


@contextmanager
def schedule_resets(app):
    stop = Event()

    def run():
        delay = RESET_SECONDS
        while not stop.wait(delay):
            try:
                reset(app)
            except Exception:
                app.logger.exception("No se pudo reiniciar la demo.")
                delay = 60
            else:
                delay = RESET_SECONDS

    worker = Thread(target=run, name="nutrilin-demo-reset", daemon=True)
    worker.start()
    try:
        yield
    finally:
        stop.set()
        worker.join()
