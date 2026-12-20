"""Web: registrar, revisar el día, resúmenes con gráficas, Apple Salud, asistente y exportación."""
import csv
import datetime as dt
import io
import json
import uuid

from flask import Blueprint, Response, abort, current_app, flash, redirect, render_template, request, url_for

from . import ai, dates, entries, photos, stats
from .db import get_db, now_iso

bp = Blueprint("views", __name__)


def _day_arg():
    return dates.parse_date(request.args.get("fecha"), dates.today())


def _now_hhmm():
    return dates.now().strftime("%H:%M")


@bp.get("/")
def today_view():
    day = _day_arg()
    data = stats.summary("day", day)
    groups = {m: [] for m in entries.MEALS}
    others = []
    for e in data["entries"]:
        (groups[e["meal"]] if e["kind"] == "comida" and e["meal"] in groups else others).append(e)
    return render_template("today.html", day=day, data=data, groups=groups, others=others,
                           frequent=entries.frequent(12), ai_ready=ai.is_configured(), now_hhmm=_now_hhmm(),
                           default_meal=entries.meal_for_time(_now_hhmm()))


@bp.post("/estimar")
def estimate():
    text = request.form.get("text", "")
    meal = request.form.get("meal") or None
    kind = request.form.get("kind") or None
    day = dates.parse_date(request.form.get("date"), dates.today())
    upload = request.files.get("photo")
    data = upload.read() if upload and upload.filename else None
    try:
        photo_id, mime = photos.save(data) if data else (None, None)
        proposal = ai.estimate(text=text, image=data, mime=mime, meal=meal if meal in entries.MEALS else None,
                               hint_kind=kind if kind in ("comida", "alcohol") else None)
    except (ai.AIError, photos.PhotoError) as e:
        flash(str(e), "error")
        return redirect(url_for("views.today_view", fecha=day.isoformat()))
    proposal.update(photo_id=photo_id, description=text.strip()[:500] or None, date=day.isoformat(),
                    time=request.form.get("time") or _now_hhmm(), uid=uuid.uuid4().hex)
    if proposal["kind"] == "comida" and not proposal.get("meal"):
        proposal["meal"] = entries.meal_for_time(proposal["time"])
    return render_template("confirm.html", p=proposal, items_json=json.dumps(proposal["items"], ensure_ascii=False))


def _form_values(source="web"):
    f = request.form
    values = {k: f.get(k) for k in ("uid", "kind", "meal", "title", "description", "date", "time", "kcal", "protein_g",
                                     "carbs_g", "fat_g", "drinks", "water_ml", "confidence", "ai_model")}
    values["items"] = f.get("items") or None
    values["source"] = f.get("source") if f.get("source") in entries.SOURCES else source
    return {k: v for k, v in values.items() if v not in (None, "")}


@bp.post("/guardar")
def save():
    values = _form_values()
    try:
        clean = entries.clean(values)
    except entries.Invalid as e:
        flash(e.message, "error")
        return redirect(url_for("views.today_view", fecha=values.get("date")))
    db = get_db()
    with db:
        row, created = entries.create(clean, request.form.get("photo_id") or None)
    flash(f"Registrado: {row['title']} ({entries.fmt_kcal(row['kcal'])} kcal)." if created else "Ese registro ya estaba guardado.", "ok")
    return redirect(url_for("views.today_view", fecha=row["date"]))


@bp.post("/rapido")
def quick():
    """Agua (250/500 ml) o repetir un registro frecuente, sin consultar a Gemini."""
    day = dates.parse_date(request.form.get("date"), dates.today())
    base = {"uid": uuid.uuid4().hex, "date": day.isoformat(), "time": _now_hhmm()}
    if request.form.get("water_ml"):
        values = {**base, "kind": "agua", "title": "Agua", "water_ml": request.form["water_ml"], "source": "web"}
    else:
        freq = next((f for f in entries.frequent(50) if f["title"] == request.form.get("title")
                     and f["kind"] == request.form.get("kind")), None)
        if freq is None:
            abort(400, "Ese registro frecuente ya no existe.")
        values = {**base, **{k: freq[k] for k in ("kind", "title", "kcal", "protein_g", "carbs_g", "fat_g", "drinks", "items")},
                  "meal": entries.meal_for_time(base["time"]) if freq["kind"] == "comida" else None, "source": "frecuente"}
        values = {k: v for k, v in values.items() if v is not None}
    try:
        clean = entries.clean(values)
    except entries.Invalid as e:
        flash(e.message, "error")
        return redirect(url_for("views.today_view", fecha=day.isoformat()))
    db = get_db()
    with db:
        row, _ = entries.create(clean)
    flash(f"Registrado: {row['title']}.", "ok")
    return redirect(url_for("views.today_view", fecha=day.isoformat()))


@bp.route("/registro/<uid>", methods=["GET", "POST"])
def edit(uid):
    row = entries.get(uid)
    if row is None or row["deleted_at"]:
        abort(404, "El registro no existe.")
    if request.method == "POST":
        if request.form.get("action") == "delete":
            db = get_db()
            with db:
                entries.delete(uid)
            flash("Registro eliminado.", "ok")
            return redirect(url_for("views.today_view", fecha=row["date"]))
        values = _form_values(row["source"])
        values["uid"] = uid
        # Si cambian las kcal a mano, el desglose de la IA deja de cuadrar: se conserva como referencia.
        try:
            clean = entries.clean(values, old=row)
        except entries.Invalid as e:
            flash(e.message, "error")
            return redirect(url_for("views.edit", uid=uid))
        db = get_db()
        with db:
            entries.update(uid, clean)
        flash("Registro actualizado.", "ok")
        return redirect(url_for("views.today_view", fecha=clean["date"]))
    return render_template("edit.html", e=entries.entry_json(row))


@bp.get("/resumen")
def summary():
    period = request.args.get("periodo", "week")
    if period not in dates.PERIODS:
        period = "week"
    data = stats.summary(period, _day_arg())
    chart = {"period": period, "series": data["series"], "by_meal": data["by_meal"],
             "meal_labels": entries.MEAL_LABELS, "drinks_by_type": data["drinks_by_type"]}
    return render_template("summary.html", data=data, period=period, chart_json=json.dumps(chart, ensure_ascii=False))


@bp.get("/salud")
def health():
    end = _day_arg()
    start = end.replace(day=1) if request.args.get("mes") else end - dt.timedelta(days=29)
    days = list(reversed(stats.range_summary(start, end)["days"]))
    last_sync = get_db().execute("SELECT MAX(updated_at) FROM health_days").fetchone()[0]
    return render_template("health.html", days=days, last_sync=last_sync, end=end)


@bp.route("/asistente", methods=["GET", "POST"])
def assistant():
    db = get_db()
    if request.method == "POST":
        if request.form.get("action") == "clear":
            with db:
                db.execute("DELETE FROM chat_messages")
            return redirect(url_for("views.assistant"))
        question = request.form.get("question", "").strip()
        history = [dict(r) for r in db.execute("SELECT role, text FROM chat_messages ORDER BY id DESC LIMIT 6")][::-1]
        try:
            answer, model = ai.ask(question, history)
        except ai.AIError as e:
            flash(str(e), "error")
            return redirect(url_for("views.assistant"))
        with db:
            db.execute("INSERT INTO chat_messages (ts, role, text) VALUES (?,?,?)", (now_iso(), "user", question[:500]))
            db.execute("INSERT INTO chat_messages (ts, role, text, model) VALUES (?,?,?,?)", (now_iso(), "model", answer, model))
        return redirect(url_for("views.assistant"))
    messages = db.execute("SELECT * FROM chat_messages ORDER BY id DESC LIMIT 40").fetchall()[::-1]
    return render_template("assistant.html", messages=messages, ai_ready=ai.is_configured(), usage=ai.usage_today(),
                           model=ai.chat_model())


@bp.get("/foto/<photo_id>")
def photo(photo_id):
    found = photos.load(photo_id)
    if not found:
        abort(404, "La foto ya se borró (se guardan solo un día).")
    return Response(found[0], mimetype=found[1])


def csv_response():
    if current_app.config["DEMO_MODE"]:
        abort(403, "Las exportaciones de datos están desactivadas en la demo.")
    out = io.StringIO()
    w = csv.writer(out)
    w.writerow(["fecha", "hora", "tipo", "comida", "titulo", "kcal", "proteina_g", "carbohidratos_g", "grasa_g",
                "bebidas", "agua_ml", "origen", "descripcion"])
    for r in get_db().execute("SELECT * FROM entries WHERE deleted_at IS NULL ORDER BY date, time, id"):
        w.writerow([r["date"], r["time"], r["kind"], r["meal"] or "", r["title"], r["kcal"], r["protein_g"] or "",
                    r["carbs_g"] or "", r["fat_g"] or "", r["drinks"] or "", r["water_ml"] or "", r["source"], r["description"] or ""])
    return Response("﻿" + out.getvalue(), mimetype="text/csv",
                    headers={"Content-Disposition": f"attachment; filename=nutrilin-{dates.today().isoformat()}.csv"})


@bp.get("/exportar")
def export():
    return csv_response()
