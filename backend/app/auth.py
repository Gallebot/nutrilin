"""Acceso web con la misma contraseña de Organizador (se lee de su base en solo lectura)."""
import hmac
from urllib.parse import urlsplit

from flask import Blueprint, current_app, flash, redirect, render_template, request, session, url_for
from werkzeug.security import check_password_hash

from .api import rate_limited, record_failure
from .db import get_setting
from .organizador import password_hash, password_version, uses_organizador

bp = Blueprint("auth", __name__)


def safe_next(value):
    """Solo rutas locales, para no redirigir a sitios externos."""
    parts = urlsplit(value or "")
    if parts.scheme or parts.netloc or not (value or "").startswith("/") or value.startswith("//"):
        return None
    return value


@bp.before_app_request
def require_login():
    if request.path.startswith("/api/") or request.endpoint in ("auth.login", "static"):
        return None
    if session.get("user") and hmac.compare_digest(session.get("pwv", ""), password_version()):
        return None
    session.pop("user", None)  # la contraseña cambió en Organizador o no hay sesión
    return redirect(url_for("auth.login", next=request.full_path.rstrip("?")))


@bp.route("/login", methods=["GET", "POST"])
def login():
    demo = current_app.config["DEMO_MODE"]
    current = password_hash()
    if request.method == "POST":
        ip = request.remote_addr or "?"
        user = get_setting("username") if demo else "owner"
        password = request.form.get("password", "")
        if not demo and rate_limited(ip):
            flash("Demasiados intentos fallidos. Espera unos minutos.", "error")
        elif demo and (request.form.get("username") != user or password != current_app.config["DEMO_PASSWORD"]):
            flash("Usuario o contraseña de demo incorrectos.", "error")
        elif current and (demo or check_password_hash(current, password)):
            session.clear()
            session["user"] = user
            session["pwv"] = password_version(current)
            session.permanent = True
            return redirect(safe_next(request.args.get("next")) or url_for("views.today_view"))
        else:
            record_failure(ip)
            flash("Contraseña incorrecta.", "error")
    return render_template("login.html", configured=bool(current), shared=uses_organizador())


@bp.route("/logout", methods=["POST"])
def logout():
    session.clear()
    return redirect(url_for("auth.login"))
