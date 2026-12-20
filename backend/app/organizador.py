"""Puente de solo lectura con Organizador: contraseña compartida y clave de Gemini.

Nutrilin nunca escribe en la base de Organizador. Si NUTRILIN_ORGANIZADOR_DB no está configurado (desarrollo,
pruebas), se usa la contraseña propia guardada con `manage.py set-password`.
"""
import hashlib
import os
import sqlite3
from pathlib import Path

from flask import current_app

from .db import get_setting


def _read_organizador_setting(key):
    path = current_app.config.get("ORGANIZADOR_DB")
    if not path or not Path(path).exists():
        return None
    # La base de Organizador usa WAL. Con el volumen montado en solo lectura, mode=ro falla si no existen los
    # archivos -wal/-shm; en ese caso no hay cambios pendientes y immutable=1 lee el archivo tal cual.
    for flags in ("mode=ro", "mode=ro&immutable=1"):
        try:
            con = sqlite3.connect(f"file:{path}?{flags}", uri=True, timeout=5)
            try:
                row = con.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
                return row[0] if row else None
            finally:
                con.close()
        except sqlite3.OperationalError:
            continue
    return None


def uses_organizador():
    return bool(current_app.config.get("ORGANIZADOR_DB"))


def password_hash():
    if uses_organizador():
        return _read_organizador_setting("password_hash") or ""
    return get_setting("password_hash", "")


def password_version(value=None):
    """Huella de la contraseña vigente: si cambia en Organizador, las sesiones de Nutrilin se invalidan."""
    value = password_hash() if value is None else value
    return hashlib.sha256(value.encode()).hexdigest() if value else ""


def gemini_api_key():
    key = os.environ.get("GEMINI_API_KEY")
    if key:
        return key.strip()
    if current_app.config["DEMO_MODE"]:
        return None
    candidates = [Path(current_app.config["DATA_DIR"]) / "gemini_api_key"]
    if current_app.config.get("ORGANIZADOR_DATA_DIR"):
        candidates.insert(0, Path(current_app.config["ORGANIZADOR_DATA_DIR"]) / "gemini_api_key")
    for f in candidates:
        try:
            if f.exists():
                value = f.read_text().strip()
                if value:
                    return value
        except OSError:
            continue
    return None
