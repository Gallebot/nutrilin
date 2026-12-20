import os
import secrets
from pathlib import Path

from flask import Flask, abort, render_template, request, session

from . import db as dbm
from .dates import today

ROOT = Path(__file__).resolve().parent.parent


def create_app(config=None):
    app = Flask(__name__)
    data_dir = Path(os.environ.get("NUTRILIN_DATA_DIR", ROOT / "data"))
    app.config.update(
        DEMO_MODE=os.environ.get("DEMO_MODE") == "1",
        DATABASE=str(data_dir / "nutrilin.db"),
        DATA_DIR=str(data_dir),
        PHOTO_DIR=str(data_dir / "fotos"),
        PHOTO_HOURS=int(os.environ.get("NUTRILIN_PHOTO_HOURS", "24")),
        # Base de Organizador (solo lectura): de ahí sale la contraseña compartida.
        ORGANIZADOR_DB=os.environ.get("NUTRILIN_ORGANIZADOR_DB") or None,
        ORGANIZADOR_DATA_DIR=os.environ.get("NUTRILIN_ORGANIZADOR_DATA_DIR") or None,
        SESSION_COOKIE_HTTPONLY=True,
        SESSION_COOKIE_SAMESITE="Lax",
        SESSION_COOKIE_SECURE=os.environ.get("NUTRILIN_COOKIE_SECURE") == "1",
        SESSION_COOKIE_NAME="nutrilin_session",  # no chocar con la cookie de Organizador en el mismo host
        PERMANENT_SESSION_LIFETIME=8 * 3600,
        MAX_CONTENT_LENGTH=int(float(os.environ.get("NUTRILIN_MAX_PHOTO_MB", "10")) * 1024 * 1024) + 64 * 1024,
    )
    if config:
        app.config.update(config)

    app.teardown_appcontext(dbm.close_db)
    if app.config["DEMO_MODE"]:
        from . import demo

        app.secret_key = app.secret_key or secrets.token_hex(32)
        demo.configure(app)
    else:
        data_dir.mkdir(parents=True, exist_ok=True)
        Path(app.config["PHOTO_DIR"]).mkdir(parents=True, exist_ok=True)

    # En el backend personal la clave de sesión persiste entre arranques.
    if not app.secret_key:
        key_file = data_dir / "secret_key"
        if not key_file.exists():
            key_file.write_text(secrets.token_hex(32))
            try:
                key_file.chmod(0o600)
            except OSError:
                pass
        app.config["SECRET_KEY"] = key_file.read_text().strip()

    @app.before_request
    def csrf_protect():
        if request.path.startswith("/api/"):
            return None  # La API usa un token Bearer, nunca cookies del navegador.
        if request.method == "POST":
            token = session.get("csrf")
            if not token or not secrets.compare_digest(token, request.form.get("csrf", "")):
                abort(400, "Token de formulario inválido; recargue la página.")

    @app.before_request
    def purge_photos():
        from .photos import purge_if_due
        if not app.config["DEMO_MODE"]:
            purge_if_due()

    @app.after_request
    def security_headers(resp):
        resp.headers["X-Content-Type-Options"] = "nosniff"
        resp.headers["Referrer-Policy"] = "same-origin"
        resp.headers["X-Frame-Options"] = "DENY"
        resp.headers["Content-Security-Policy"] = (
            "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; "
            "script-src 'self'; frame-ancestors 'none'"
        )
        resp.headers["Cache-Control"] = "no-store"
        return resp

    @app.context_processor
    def inject():
        from .entries import MEAL_LABELS, fmt_kcal
        if "csrf" not in session:
            session["csrf"] = secrets.token_hex(16)
        return {"csrf_token": session["csrf"], "today": today(), "MEAL_LABELS": MEAL_LABELS, "kcal": fmt_kcal}

    @app.errorhandler(400)
    @app.errorhandler(403)
    @app.errorhandler(404)
    @app.errorhandler(405)
    @app.errorhandler(413)
    @app.errorhandler(415)
    @app.errorhandler(428)
    def http_error(err):
        if request.path.startswith("/api/"):
            return {"error": {"code": "http_error", "message": err.description}}, err.code
        return render_template("error.html", err=err), err.code

    from . import api, auth, views

    for mod in (auth, views, api):
        app.register_blueprint(mod.bp)
    return app
