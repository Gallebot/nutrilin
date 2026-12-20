"""Fechas locales y periodos de resumen (día, semana lunes-domingo, mes, año)."""
import calendar
import datetime as dt
import os
from zoneinfo import ZoneInfo

DEFAULT_TZ = "America/Mexico_City"
PERIODS = ("day", "week", "month", "year")
MONTHS = ("ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic")
MONTHS_LONG = ("enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre",
               "octubre", "noviembre", "diciembre")
WEEKDAYS = ("lun", "mar", "mié", "jue", "vie", "sáb", "dom")


def tz():
    return ZoneInfo(os.environ.get("NUTRILIN_TZ", DEFAULT_TZ))


def now():
    return dt.datetime.now(tz())


def today():
    return now().date()


def parse_date(value, default=None):
    try:
        return dt.date.fromisoformat(value) if value else default
    except (TypeError, ValueError):
        return default


def period_bounds(period, ref):
    """Devuelve (inicio, fin) inclusivos del periodo que contiene la fecha ref."""
    if period == "day":
        return ref, ref
    if period == "week":
        start = ref - dt.timedelta(days=ref.weekday())
        return start, start + dt.timedelta(days=6)
    if period == "month":
        return ref.replace(day=1), ref.replace(day=calendar.monthrange(ref.year, ref.month)[1])
    if period == "year":
        return dt.date(ref.year, 1, 1), dt.date(ref.year, 12, 31)
    raise ValueError(period)


def shift_period(period, ref, k):
    """La fecha equivalente k periodos antes/después (para navegar)."""
    if period == "day":
        return ref + dt.timedelta(days=k)
    if period == "week":
        return ref + dt.timedelta(weeks=k)
    if period == "month":
        idx = ref.year * 12 + ref.month - 1 + k
        y, m = divmod(idx, 12)
        return dt.date(y, m + 1, 1)
    return dt.date(ref.year + k, 1, 1)


def period_label(period, start, end):
    if period == "day":
        return f"{WEEKDAYS[start.weekday()]} {start.day} {MONTHS[start.month - 1]} {start.year}"
    if period == "week":
        return f"{start.day} {MONTHS[start.month - 1]} – {end.day} {MONTHS[end.month - 1]} {end.year}"
    if period == "month":
        return f"{MONTHS_LONG[start.month - 1]} {start.year}"
    return str(start.year)


def days_between(start, end):
    d = start
    while d <= end:
        yield d
        d += dt.timedelta(days=1)
