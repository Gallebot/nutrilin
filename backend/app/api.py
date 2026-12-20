"""API personal para el iPhone (/api/v1). Token Bearer de 30 días; la contraseña es la de Organizador."""
import datetime as dt
import hashlib
import hmac
import re
import secrets
import time

from flask import Blueprint, Response, current_app, g, jsonify, request
from werkzeug.security import check_password_hash

from . import ai, dates, entries, photos, stats
from .db import get_db
from .organizador import password_hash, password_version

bp = Blueprint("api", __name__, url_prefix="/api/v1")
SESSION_SECONDS = 30 * 24 * 3600
API_VERSION = 1


class APIProblem(Exception):
    def __init__(self, status, code, message):
        self.status, self.code, self.message = status, code, message


def problem(status, code, message):
    raise APIProblem(status, code, message)


@bp.errorhandler(APIProblem)
def api_problem(error):
    return jsonify(error={"code": error.code, "message": error.message}), error.status


@bp.errorhandler(entries.Invalid)
def invalid(error):
    return jsonify(error={"code": error.code, "message": error.message}), 422


@bp.errorhandler(ai.AIError)
def ai_error(error):
    return jsonify(error={"code": "ai_error", "message": str(error)}), 502


@bp.errorhandler(photos.PhotoError)
def photo_error(error):
    return jsonify(error={"code": "invalid_photo", "message": str(error)}), 422


def rate_limited(ip):
    """Cinco intentos fallidos cada cinco minutos por IP (compartido entre web y API)."""
    db, now = get_db(), int(time.time())
    with db:
        db.execute("DELETE FROM login_attempts WHERE ts < ?", (now - 300,))
    return db.execute("SELECT COUNT(*) FROM login_attempts WHERE ip=?", (ip,)).fetchone()[0] >= 5


def record_failure(ip):
    db = get_db()
    with db:
        db.execute("INSERT INTO login_attempts VALUES (?,?)", (ip, int(time.time())))


@bp.before_request
def authenticate():
    if request.endpoint in ("api.login", "api.health_check"):
        return
    value = request.headers.get("Authorization", "")
    if not value.startswith("Bearer ") or len(value) > 256:
        problem(401, "unauthorized", "Inicia sesión para continuar.")
    token_hash = hashlib.sha256(value[7:].encode()).hexdigest()
    session = get_db().execute("SELECT * FROM api_sessions WHERE token_hash=?", (token_hash,)).fetchone()
    current = password_version()
    if (not session or session["expires_at"] <= time.time() or not current
            or not hmac.compare_digest(session["password_version"], current)):
        problem(401, "unauthorized", "La sesión venció. Vuelve a iniciar sesión.")
    g.api_token_hash = token_hash


def _json_body(allowed=None):
    if not request.is_json:
        problem(415, "json_required", "Envía los datos como application/json.")
    value = request.get_json(silent=True)
    if not isinstance(value, dict):
        problem(400, "invalid_json", "La petición debe ser un objeto JSON válido.")
    if allowed is not None and set(value) - set(allowed):
        problem(422, "unknown_fields", "La petición contiene campos no admitidos.")
    return value


def _revision_matches(row):
    value = request.headers.get("If-Match")
    if value is None:
        return
    match = re.fullmatch(r'"([1-9][0-9]{0,15})"', value)
    if not match:
        problem(422, "invalid_revision", "La versión del registro no es válida.")
    if int(match.group(1)) != row["revision"]:
        problem(409, "stale_record", "El registro cambió desde que lo abriste. Recarga su versión actual.")


def _date_arg(name="date"):
    value = request.args.get(name)
    if value is None:
        return dates.today()
    day = dates.parse_date(value)
    if day is None:
        problem(422, "invalid_date", "La fecha debe usar AAAA-MM-DD.")
    return day


# ---- Sesión ----------------------------------------------------------------------------------------------------

@bp.get("/health")
def health_check():
    return jsonify(ok=True, app="nutrilin", api_version=API_VERSION)


@bp.post("/session")
def login():
    values = _json_body(("password", "device_name"))
    password = values.get("password")
    if not isinstance(password, str) or not 1 <= len(password) <= 1024:
        problem(422, "invalid_password", "Introduce tu contraseña de Organizador.")
    device = values.get("device_name") if isinstance(values.get("device_name"), str) else "iPhone"
    ip = request.remote_addr or "unknown"
    if rate_limited(ip):
        problem(429, "rate_limited", "Demasiados intentos. Espera cinco minutos e inténtalo de nuevo.")
    current = password_hash()
    if not current or not check_password_hash(current, password):
        record_failure(ip)
        problem(401, "invalid_credentials", "Contraseña incorrecta.")
    token, now = secrets.token_urlsafe(32), int(time.time())
    db = get_db()
    with db:
        db.execute("DELETE FROM login_attempts WHERE ip=?", (ip,))
        db.execute("DELETE FROM api_sessions WHERE expires_at<=?", (now,))
        db.execute("INSERT INTO api_sessions VALUES (?,?,?,?,?)", (
            hashlib.sha256(token.encode()).hexdigest(), device[:80] or "iPhone", password_version(current), now, now + SESSION_SECONDS))
    expires = dt.datetime.fromtimestamp(now + SESSION_SECONDS, dt.timezone.utc).isoformat()
    return jsonify(token=token, expires_at=expires)


@bp.delete("/session")
def logout():
    db = get_db()
    with db:
        db.execute("DELETE FROM api_sessions WHERE token_hash=?", (g.api_token_hash,))
    return jsonify(ok=True)


@bp.get("/status")
def status():
    return jsonify(api_version=API_VERSION, ai_configured=ai.is_configured(), estimate_model=ai.estimate_model(),
                   chat_model=ai.chat_model(), ai_usage_today=ai.usage_today(), photo_hours=_photo_hours(),
                   today=dates.today().isoformat(), timezone=str(dates.tz()),
                   meal_schedule=entries.meal_schedule())


def _photo_hours():
    return current_app.config["PHOTO_HOURS"]


# ---- Registros -------------------------------------------------------------------------------------------------

@bp.get("/entries")
def list_entries():
    since = request.args.get("since")
    if since is not None:
        if not re.fullmatch(r"\d{1,18}", since):
            problem(422, "invalid_cursor", "El cursor de sincronización no es válido.")
        rows = entries.changed_since(int(since))
        cursor = rows[-1]["change_seq"] if rows else int(since)
        return jsonify(items=[entries.entry_json(r) for r in rows], cursor=cursor, has_more=len(rows) == 500)
    return jsonify(items=[entries.entry_json(r) for r in entries.for_day(_date_arg())])


@bp.get("/entries/<uid>")
def entry_detail(uid):
    row = entries.get(uid)
    if row is None:
        problem(404, "not_found", "El registro no existe.")
    return jsonify(entries.entry_json(row))


@bp.post("/entries")
def create_entry():
    values = _json_body()
    photo_id = values.get("photo_id") if isinstance(values.get("photo_id"), str) else None
    clean = entries.clean(values)
    db = get_db()
    with db:
        row, created = entries.create(clean, photo_id)
    return jsonify(entries.entry_json(row)), 201 if created else 200


@bp.patch("/entries/<uid>")
def update_entry(uid):
    old = entries.get(uid)
    if old is None or old["deleted_at"]:
        problem(404, "not_found", "El registro ya no existe.")
    _revision_matches(old)
    values = _json_body()
    values["uid"] = uid
    clean = entries.clean(values, old=old)
    db = get_db()
    with db:
        row = entries.update(uid, clean)
    return jsonify(entries.entry_json(row))


@bp.delete("/entries/<uid>")
def delete_entry(uid):
    old = entries.get(uid)
    if old is None:
        problem(404, "not_found", "El registro no existe.")
    if old["deleted_at"]:
        return jsonify(entries.entry_json(old))  # borrar dos veces es inofensivo
    _revision_matches(old)
    db = get_db()
    with db:
        row = entries.delete(uid)
    return jsonify(entries.entry_json(row))


@bp.get("/frequent")
def frequent():
    return jsonify(items=entries.frequent())


# ---- Estimación con Gemini -------------------------------------------------------------------------------------

@bp.post("/estimate")
def estimate():
    """Multipart (campo `photo` + `text`, `meal`, `kind`) o JSON {text, meal, kind}. Devuelve una propuesta."""
    if request.mimetype == "multipart/form-data":
        form = request.form
        upload = request.files.get("photo")
        data = upload.read() if upload else None
    else:
        form = _json_body(("text", "meal", "kind"))
        data = None
    text = form.get("text") or ""
    meal = form.get("meal") or None
    if meal is not None and meal not in entries.MEALS:
        problem(422, "invalid_meal", "La comida debe ser desayuno, almuerzo, comida, cena o colación.")
    kind = form.get("kind") or None
    if kind not in (None, "comida", "alcohol"):
        problem(422, "invalid_kind", "El tipo debe ser comida o alcohol.")
    photo_id, mime = (photos.save(data) if data else (None, None))
    proposal = ai.estimate(text=text, image=data, mime=mime, meal=meal, hint_kind=kind)
    proposal["photo_id"] = photo_id
    proposal["description"] = text.strip()[:500] or None
    return jsonify(proposal)


# ---- Apple Salud -----------------------------------------------------------------------------------------------

@bp.put("/health/days")
def put_health():
    body = _json_body(("days",))
    days = body.get("days")
    if not isinstance(days, list) or len(days) > 400:
        problem(422, "invalid_days", "Envía una lista de hasta 400 días.")
    clean = []
    limits = {"steps": 200000, "active_kcal": 20000, "basal_kcal": 10000, "exercise_min": 1440, "sleep_min": 1440,
              "sleep_deep_min": 1440, "sleep_rem_min": 1440, "sleep_core_min": 1440, "awake_min": 1440,
              "resting_hr": 250, "weight_kg": 500}
    for day in days:
        if not isinstance(day, dict) or dates.parse_date(day.get("date")) is None:
            problem(422, "invalid_date", "Cada día necesita una fecha AAAA-MM-DD.")
        item = {"date": day["date"]}
        for key, maximum in limits.items():
            value = day.get(key)
            if value is None:
                item[key] = None
                continue
            if isinstance(value, bool) or not isinstance(value, (int, float)) or not 0 <= value <= maximum:
                problem(422, "invalid_field", f"El valor {key} del {day['date']} no es válido.")
            item[key] = round(float(value), 1) if key in ("resting_hr", "weight_kg") else int(round(value))
        clean.append(item)
    db = get_db()
    with db:
        saved = stats.upsert_health(clean)
    return jsonify(saved=saved)


# ---- Resúmenes y asistente -------------------------------------------------------------------------------------

@bp.get("/summary")
def summary():
    period = request.args.get("period", "day")
    if period not in dates.PERIODS:
        problem(422, "invalid_period", "El periodo debe ser day, week, month o year.")
    data = stats.summary(period, _date_arg())
    return jsonify(data)


@bp.post("/assistant")
def assistant():
    body = _json_body(("question", "history"))
    history = body.get("history") if isinstance(body.get("history"), list) else []
    history = [h for h in history if isinstance(h, dict) and h.get("role") in ("user", "model") and isinstance(h.get("text"), str)]
    answer, model = ai.ask(body.get("question"), history)
    return jsonify(answer=answer, model=model)


@bp.get("/photos/<photo_id>")
def photo(photo_id):
    if not re.fullmatch(r"[A-Za-z0-9_-]{10,40}", photo_id):
        problem(404, "not_found", "La foto no existe.")
    found = photos.load(photo_id)
    if not found:
        problem(404, "not_found", "La foto ya se borró (se guardan solo un día).")
    return Response(found[0], mimetype=found[1])


@bp.get("/export.csv")
def export_csv():
    from .views import csv_response
    return csv_response()
