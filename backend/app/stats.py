"""Resúmenes diario, semanal, mensual y anual. Cálculo local y determinista (no depende de Gemini)."""
import datetime as dt
from collections import Counter, defaultdict

from . import dates, entries
from .db import get_db

HEALTH_FIELDS = ("steps", "active_kcal", "basal_kcal", "exercise_min", "sleep_min", "sleep_deep_min", "sleep_rem_min",
                 "sleep_core_min", "awake_min", "resting_hr", "weight_kg")


def _rows(start, end):
    return get_db().execute("SELECT * FROM entries WHERE date BETWEEN ? AND ? AND deleted_at IS NULL ORDER BY date, time, id",
                            (start.isoformat(), end.isoformat())).fetchall()


def _health(start, end):
    rows = get_db().execute("SELECT * FROM health_days WHERE date BETWEEN ? AND ?", (start.isoformat(), end.isoformat()))
    return {r["date"]: {k: r[k] for k in HEALTH_FIELDS} for r in rows}


def _avg(values, digits=0):
    values = [v for v in values if v is not None]
    if not values:
        return None
    value = sum(values) / len(values)
    return round(value, digits) if digits else int(round(value))


def _day_point(day, rows, health):
    t = entries.totals(rows)
    h = health.get(day.isoformat(), {})
    point = {"date": day.isoformat(), "label": f"{dates.WEEKDAYS[day.weekday()]} {day.day}",
             "kcal": t["kcal"], "food_kcal": t["food_kcal"], "alcohol_kcal": t["alcohol_kcal"], "drinks": t["drinks"],
             "water_ml": t["water_ml"], "protein_g": t["protein_g"], "carbs_g": t["carbs_g"], "fat_g": t["fat_g"],
             "logged": any(r["kind"] == "comida" for r in rows)}
    point.update({k: h.get(k) for k in HEALTH_FIELDS})
    burned = (h.get("active_kcal") or 0) + (h.get("basal_kcal") or 0)
    point["burned_kcal"] = burned or None
    point["balance_kcal"] = (t["kcal"] - burned) if (burned and point["logged"]) else None
    return point


def range_summary(start, end, bucket="day"):
    rows = _rows(start, end)
    health = _health(start, end)
    by_day = defaultdict(list)
    for r in rows:
        by_day[r["date"]].append(r)
    days = [_day_point(d, by_day.get(d.isoformat(), []), health) for d in dates.days_between(start, end)]
    if bucket == "day":
        series = days
    else:
        months = defaultdict(list)
        for p in days:
            months[p["date"][:7]].append(p)
        series = []
        for key in sorted(months):
            ps = months[key]
            logged = [p for p in ps if p["logged"]]
            weights = [p["weight_kg"] for p in ps if p["weight_kg"] is not None]
            series.append({
                "date": key + "-01", "label": dates.MONTHS[int(key[5:7]) - 1],
                "kcal": sum(p["kcal"] for p in ps),
                "kcal_avg": _avg([p["kcal"] for p in logged]),
                "drinks": round(sum(p["drinks"] for p in ps), 1),
                "alcohol_days": sum(1 for p in ps if p["drinks"] > 0),
                "water_ml": sum(p["water_ml"] for p in ps),
                "logged_days": len(logged),
                "steps": _avg([p["steps"] for p in ps]),
                "active_kcal": _avg([p["active_kcal"] for p in ps]),
                "basal_kcal": _avg([p["basal_kcal"] for p in ps]),
                "sleep_min": _avg([p["sleep_min"] for p in ps]),
                "weight_kg": weights[-1] if weights else None,
            })
    return {"rows": rows, "days": days, "series": series}


def summary(period, ref):
    start, end = dates.period_bounds(period, ref)
    data = range_summary(start, end, "month" if period == "year" else "day")
    rows, days = data["rows"], data["days"]
    totals = entries.totals(rows)
    logged = [p for p in days if p["logged"]]
    alcohol_days = [p["date"] for p in days if p["drinks"] > 0]
    by_meal = {m: 0 for m in entries.MEALS}
    for r in rows:
        if r["kind"] == "comida" and r["meal"]:
            by_meal[r["meal"]] += r["kcal"]
    drinks_by_type = Counter()
    foods = Counter()
    food_kcal = defaultdict(list)
    for r in rows:
        if r["kind"] == "alcohol":
            drinks_by_type[r["title"]] += r["drinks"] or 0
        elif r["kind"] == "comida":
            foods[r["title"]] += 1
            food_kcal[r["title"]].append(r["kcal"])
    weights = [(p["date"], p["weight_kg"]) for p in days if p["weight_kg"] is not None]
    health = {
        "steps": _avg([p["steps"] for p in days]),
        "active_kcal": _avg([p["active_kcal"] for p in days]),
        "basal_kcal": _avg([p["basal_kcal"] for p in days]),
        "exercise_min": _avg([p["exercise_min"] for p in days]),
        "sleep_min": _avg([p["sleep_min"] for p in days]),
        "resting_hr": _avg([p["resting_hr"] for p in days], 1),
        "weight_kg": weights[-1][1] if weights else None,
        "weight_change_kg": round(weights[-1][1] - weights[0][1], 1) if len(weights) > 1 else None,
    }
    if period == "day":
        health = {k: days[0][k] for k in (*HEALTH_FIELDS, "burned_kcal", "balance_kcal")}
        health["weight_change_kg"] = None
    result = {
        "period": period, "date": ref.isoformat(), "start": start.isoformat(), "end": end.isoformat(),
        "label": dates.period_label(period, start, end),
        "prev": dates.shift_period(period, start, -1).isoformat(),
        "next": dates.shift_period(period, start, 1).isoformat(),
        "totals": totals,
        "averages": {
            "kcal": _avg([p["kcal"] for p in logged]),
            "drinks_per_week": round(totals["drinks"] / max(1, len(days)) * 7, 1),
            "water_ml": _avg([p["water_ml"] for p in days if p["water_ml"]]),
            "balance_kcal": _avg([p["balance_kcal"] for p in days]),
        },
        "logged_days": len(logged),
        "days_in_period": len(days),
        "alcohol_days": len(alcohol_days),
        "alcohol_dates": alcohol_days,
        "by_meal": by_meal,
        "drinks_by_type": [{"title": t, "drinks": round(n, 1)} for t, n in drinks_by_type.most_common()],
        "top_foods": [{"title": t, "times": n, "kcal_avg": _avg(food_kcal[t])} for t, n in foods.most_common(8)],
        "health": health,
        "series": data["series"],
    }
    if period == "day":
        result["entries"] = [entries.entry_json(r) for r in rows]
    return result


def upsert_health(days):
    """Guarda los resúmenes diarios de Apple Salud enviados por el iPhone. Devuelve cuántos se guardaron."""
    db = get_db()
    saved = 0
    for day in days:
        cols = {k: day.get(k) for k in HEALTH_FIELDS}
        cols["date"] = day["date"]
        cols["updated_at"] = dt.datetime.now().replace(microsecond=0).isoformat(sep=" ")
        db.execute(f"INSERT INTO health_days ({','.join(cols)}) VALUES ({','.join('?' for _ in cols)}) "
                   f"ON CONFLICT(date) DO UPDATE SET {','.join(k + '=excluded.' + k for k in cols if k != 'date')}",
                   tuple(cols.values()))
        saved += 1
    return saved
