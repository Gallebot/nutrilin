"""Fotos temporales de comidas. Se guardan solo NUTRILIN_PHOTO_HOURS (24 h por defecto) y luego se borran."""
import secrets
import time
from pathlib import Path

from flask import current_app

from .db import get_db

SIGNATURES = (
    (b"\xff\xd8\xff", "image/jpeg", "jpg"),
    (b"\x89PNG\r\n\x1a\n", "image/png", "png"),
)
MAX_BYTES = 8 * 1024 * 1024
_last_purge = {}


class PhotoError(Exception):
    pass


def sniff(data):
    for magic, mime, ext in SIGNATURES:
        if data.startswith(magic):
            return mime, ext
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp", "webp"
    if data[4:8] == b"ftyp" and data[8:12] in (b"heic", b"heix", b"mif1", b"msf1", b"heif"):
        return "image/heic", "heic"
    return None, None


def _path(photo_id, mime):
    ext = {"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/heic": "heic"}[mime]
    return photo_dir() / f"{photo_id}.{ext}"


def photo_dir():
    if current_app.config["DEMO_MODE"]:
        from .demo import storage_dir

        return storage_dir() / "fotos"
    return Path(current_app.config["PHOTO_DIR"])


def save(data):
    """Guarda la imagen y devuelve (id, mime). Solo acepta JPEG, PNG, WebP o HEIC reales (no confía en la extensión)."""
    if not data:
        raise PhotoError("La foto está vacía.")
    if len(data) > MAX_BYTES:
        raise PhotoError("La foto excede 8 MB. Reduce su tamaño e inténtalo de nuevo.")
    mime, _ = sniff(data)
    if not mime:
        raise PhotoError("Formato de imagen no admitido. Usa JPEG, PNG, WebP o HEIC.")
    photo_id = secrets.token_urlsafe(18)
    path = _path(photo_id, mime)
    path.write_bytes(data)
    try:
        path.chmod(0o600)
    except OSError:
        pass
    db = get_db()
    with db:
        db.execute("INSERT INTO photos (id, mime, size_bytes, created_ts) VALUES (?,?,?,?)",
                   (photo_id, mime, len(data), int(time.time())))
    return photo_id, mime


def load(photo_id):
    """(bytes, mime) o None si ya se borró."""
    row = get_db().execute("SELECT * FROM photos WHERE id=?", (photo_id,)).fetchone()
    if row is None:
        return None
    path = _path(row["id"], row["mime"])
    if not path.exists():
        return None
    return path.read_bytes(), row["mime"]


def purge(now=None):
    """Borra las fotos más antiguas que el plazo configurado. Devuelve cuántas se borraron."""
    now = now or time.time()
    limit = now - current_app.config["PHOTO_HOURS"] * 3600
    db = get_db()
    rows = db.execute("SELECT * FROM photos WHERE created_ts < ?", (limit,)).fetchall()
    for row in rows:
        try:
            _path(row["id"], row["mime"]).unlink(missing_ok=True)
        except OSError:
            pass
    with db:
        db.execute("DELETE FROM photos WHERE created_ts < ?", (limit,))
    # Archivos huérfanos (por ejemplo, si se restauró una base anterior)
    known = {r["id"] for r in db.execute("SELECT id FROM photos")}
    for f in photo_dir().glob("*.*"):
        if f.stem not in known and f.stat().st_mtime < limit:
            f.unlink(missing_ok=True)
    return len(rows)


def purge_if_due(every=600):
    key = current_app.config["DATABASE"]
    if time.time() - _last_purge.get(key, 0) < every:
        return
    _last_purge[key] = time.time()
    try:
        purge()
    except Exception:  # nunca bloquear una petición por la limpieza
        current_app.logger.exception("No se pudieron purgar las fotos")
