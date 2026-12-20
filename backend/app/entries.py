"""Validación y persistencia de registros; la usan la API del iPhone y la web por igual."""
import datetime as dt
import json
import re

from .db import get_db, next_seq, now_iso

KINDS = ("comida", "alcohol", "agua")
MEALS = ("desayuno", "almuerzo", "comida", "cena", "colacion")
MEAL_LABELS = {"desayuno": "Desayuno", "almuerzo": "Almuerzo", "comida": "Comida", "cena": "Cena", "colacion": "Colación"}
SOURCES = ("foto", "texto", "manual", "atajo", "web", "frecuente")
CONFIDENCES = ("alta", "media", "baja")
FIELDS = ("uid", "kind", "meal", "title", "description", "date", "time", "kcal", "protein_g", "carbs_g", "fat_g",
          "drinks", "water_ml", "items", "source", "confidence", "ai_model", "photo_id")
MAX_KCAL = 10000


class Invalid(Exception):
    def __init__(self, message, code="invalid_field"):
        super().__init__(message)
        self.message, self.code = message, code


def fmt_kcal(value):
    return f"{int(round(value or 0)):,}"


# Única fuente de los horarios: el iPhone los recibe en /status y los usa en la app y en Atajos.
# (momento, hora inicial incluida, hora final excluida). Fuera de estas ventanas es colación.
MEAL_WINDOWS = (("desayuno", 5, 11), ("almuerzo", 11, 13), ("comida", 13, 18), ("cena", 18, 24))
FALLBACK_MEAL = "colacion"


def meal_for_time(hhmm):
    """Comida sugerida según la hora local (horarios comunes en México)."""
    try:
        hour = int(hhmm[:2])
    except (TypeError, ValueError):
        return "comida"
    for meal, start, end in MEAL_WINDOWS:
        if start <= hour < end:
            return meal
    return FALLBACK_MEAL


def meal_schedule():
    return {"windows": [{"meal": m, "label": MEAL_LABELS[m], "start_hour": a, "end_hour": b} for m, a, b in MEAL_WINDOWS],
            "fallback": FALLBACK_MEAL}


def _text(values, key, maximum, required=False):
    value = values.get(key)
    if value is None or value == "":
        if required:
            raise Invalid(f"El campo {key} es obligatorio.")
        return None
    if not isinstance(value, str):
        raise Invalid(f"El campo {key} debe ser texto.")
    value = value.strip()
    if len(value) > maximum:
        raise Invalid(f"El campo {key} excede {maximum} caracteres.")
    if required and not value:
        raise Invalid(f"El campo {key} es obligatorio.")
    return value or None


def _number(values, key, minimum, maximum, integer=False, optional=True):
    value = values.get(key)
    if value is None or value == "":
        if optional:
            return None
        raise Invalid(f"El campo {key} es obligatorio.")
    if isinstance(value, bool):
        raise Invalid(f"El campo {key} debe ser numérico.")
    if isinstance(value, str):
        try:
            value = float(value.replace(",", ""))
        except ValueError:
            raise Invalid(f"El campo {key} debe ser numérico.")
    if not isinstance(value, (int, float)) or value != value or not minimum <= value <= maximum:
        raise Invalid(f"El campo {key} debe estar entre {minimum} y {maximum}.")
    return int(round(value)) if integer else round(float(value), 1)


def _items(value):
    if value in (None, ""):
        return None
    if isinstance(value, str):
        try:
            value = json.loads(value)
        except ValueError:
            raise Invalid("El desglose de alimentos no es válido.")
    if not isinstance(value, list) or len(value) > 30:
        raise Invalid("El desglose de alimentos debe ser una lista de hasta 30 elementos.")
    clean = []
    for item in value:
        if not isinstance(item, dict):
            raise Invalid("Cada alimento del desglose debe ser un objeto.")
        clean.append({
            "name": _text(item, "name", 80, required=True),
            "portion": _text(item, "portion", 60),
            "kcal": _number(item, "kcal", 0, MAX_KCAL, integer=True, optional=False),
            "protein_g": _number(item, "protein_g", 0, 1000),
            "carbs_g": _number(item, "carbs_g", 0, 1000),
            "fat_g": _number(item, "fat_g", 0, 1000),
        })
    return clean


def clean(values, old=None):
    """Valida y normaliza. Con `old` se aplican cambios parciales sobre el registro existente."""
    if old is not None:
        merged = entry_json(old)
        merged.update({k: v for k, v in values.items() if k in FIELDS})
        values = merged
    unknown = set(values) - set(FIELDS) - {"id", "revision", "created_at", "updated_at", "deleted", "change_seq", "photo_url"}
    if unknown:
        raise Invalid("La petición contiene campos no admitidos.", "unknown_fields")
    uid = values.get("uid")
    if not isinstance(uid, str) or not re.fullmatch(r"[A-Za-z0-9_-]{8,64}", uid):
        raise Invalid("Falta un identificador válido del registro (uid).")
    kind = values.get("kind") or "comida"
    if kind not in KINDS:
        raise Invalid("El tipo de registro no es válido.")
    date = values.get("date")
    try:
        dt.date.fromisoformat(date)
    except (TypeError, ValueError):
        raise Invalid("La fecha debe usar AAAA-MM-DD.", "invalid_date")
    time = values.get("time") or "12:00"
    if not isinstance(time, str) or not re.fullmatch(r"([01]\d|2[0-3]):[0-5]\d", time[:5]):
        raise Invalid("La hora debe usar HH:MM.", "invalid_time")
    time = time[:5]
    out = {
        "uid": uid, "kind": kind, "date": date, "time": time,
        "title": _text(values, "title", 120, required=True),
        "description": _text(values, "description", 500),
        "kcal": _number(values, "kcal", 0, MAX_KCAL, integer=True, optional=False) if kind != "agua" else 0,
        "protein_g": _number(values, "protein_g", 0, 1000),
        "carbs_g": _number(values, "carbs_g", 0, 1000),
        "fat_g": _number(values, "fat_g", 0, 1000),
        "drinks": None, "water_ml": None, "meal": None,
        "items": _items(values.get("items")),
        "source": values.get("source") or "manual",
        "confidence": values.get("confidence") or None,
        "ai_model": _text(values, "ai_model", 60),
    }
    if out["source"] not in SOURCES:
        raise Invalid("El origen del registro no es válido.")
    if out["confidence"] not in (None, *CONFIDENCES):
        raise Invalid("La confianza debe ser alta, media o baja.")
    if kind == "comida":
        meal = values.get("meal") or meal_for_time(time)
        if meal not in MEALS:
            raise Invalid("La comida debe ser desayuno, almuerzo, comida, cena o colación.")
        out["meal"] = meal
    elif kind == "alcohol":
        out["drinks"] = _number(values, "drinks", 0.5, 50, optional=False)
        if values.get("meal") in MEALS:
            out["meal"] = values["meal"]
    else:
        out["water_ml"] = _number(values, "water_ml", 1, 5000, integer=True, optional=False)
        out["protein_g"] = out["carbs_g"] = out["fat_g"] = None
    return out


def entry_json(row):
    result = {k: row[k] for k in ("uid", "kind", "meal", "title", "description", "date", "time", "kcal", "protein_g",
                                   "carbs_g", "fat_g", "drinks", "water_ml", "source", "confidence", "ai_model",
                                   "revision", "change_seq", "created_at", "updated_at")}
    result["items"] = json.loads(row["items_json"]) if row["items_json"] else None
    result["deleted"] = row["deleted_at"] is not None
    photo = get_db().execute("SELECT id FROM photos WHERE entry_uid=? ORDER BY created_ts DESC LIMIT 1", (row["uid"],)).fetchone()
    result["photo_id"] = photo["id"] if photo else None
    return result


def get(uid):
    return get_db().execute("SELECT * FROM entries WHERE uid=?", (uid,)).fetchone()


def _columns(values):
    cols = {k: values[k] for k in ("kind", "meal", "title", "description", "date", "time", "kcal", "protein_g", "carbs_g",
                                   "fat_g", "drinks", "water_ml", "source", "confidence", "ai_model")}
    cols["items_json"] = json.dumps(values["items"], ensure_ascii=False) if values["items"] else None
    return cols


def create(values, photo_id=None):
    """Crea el registro. Si el uid ya existe (reintento del iPhone), devuelve el existente sin duplicar."""
    db = get_db()
    existing = get(values["uid"])
    if existing is not None:
        return existing, False
    cols = _columns(values)
    stamp = now_iso()
    cols.update(uid=values["uid"], change_seq=next_seq(), created_at=stamp, updated_at=stamp)
    db.execute(f"INSERT INTO entries ({','.join(cols)}) VALUES ({','.join('?' for _ in cols)})", tuple(cols.values()))
    if photo_id:
        db.execute("UPDATE photos SET entry_uid=? WHERE id=? AND entry_uid IS NULL", (values["uid"], photo_id))
    return get(values["uid"]), True


def update(uid, values):
    cols = _columns(values)
    cols.update(change_seq=next_seq(), updated_at=now_iso())
    get_db().execute(f"UPDATE entries SET {','.join(k + '=?' for k in cols)}, revision=revision+1 WHERE uid=?",
                     (*cols.values(), uid))
    return get(uid)


def delete(uid):
    """Borrado lógico: el iPhone necesita saberlo para quitar la muestra de Apple Salud."""
    get_db().execute("UPDATE entries SET deleted_at=?, updated_at=?, change_seq=?, revision=revision+1 WHERE uid=?",
                     (now_iso(), now_iso(), next_seq(), uid))
    return get(uid)


def for_day(day):
    return get_db().execute("SELECT * FROM entries WHERE date=? AND deleted_at IS NULL ORDER BY time, id",
                            (day.isoformat() if hasattr(day, "isoformat") else day,)).fetchall()


def changed_since(seq, limit=500):
    return get_db().execute("SELECT * FROM entries WHERE change_seq>? ORDER BY change_seq LIMIT ?", (seq, limit)).fetchall()


def frequent(limit=20, days=180):
    """Registros que repites (para volver a registrarlos sin gastar una consulta a Gemini)."""
    since = (dt.date.today() - dt.timedelta(days=days)).isoformat()
    rows = get_db().execute("""
        SELECT e.* , c.n FROM entries e JOIN (
          SELECT lower(title) AS t, kind AS k, COUNT(*) AS n, MAX(id) AS last_id FROM entries
          WHERE deleted_at IS NULL AND date>=? AND kind IN ('comida','alcohol') GROUP BY lower(title), kind HAVING n>=2
        ) c ON e.id=c.last_id ORDER BY c.n DESC, e.id DESC LIMIT ?""", (since, limit)).fetchall()
    return [{"title": r["title"], "kind": r["kind"], "meal": r["meal"], "kcal": r["kcal"], "protein_g": r["protein_g"],
             "carbs_g": r["carbs_g"], "fat_g": r["fat_g"], "drinks": r["drinks"],
             "items": json.loads(r["items_json"]) if r["items_json"] else None, "times": r["n"]} for r in rows]


def totals(rows):
    t = {"kcal": 0, "food_kcal": 0, "alcohol_kcal": 0, "protein_g": 0.0, "carbs_g": 0.0, "fat_g": 0.0,
         "drinks": 0.0, "water_ml": 0, "entries": 0}
    for r in rows:
        t["entries"] += 1
        t["kcal"] += r["kcal"] or 0
        if r["kind"] == "alcohol":
            t["alcohol_kcal"] += r["kcal"] or 0
            t["drinks"] += r["drinks"] or 0
        elif r["kind"] == "comida":
            t["food_kcal"] += r["kcal"] or 0
        t["water_ml"] += r["water_ml"] or 0
        for k in ("protein_g", "carbs_g", "fat_g"):
            t[k] += r[k] or 0
    for k in ("protein_g", "carbs_g", "fat_g", "drinks"):
        t[k] = round(t[k], 1)
    return t
