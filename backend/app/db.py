import sqlite3
from datetime import datetime

from flask import current_app, g

SCHEMA = """
CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

-- Un registro = una comida, una bebida alcohólica o agua. Las kcal del alcohol cuentan en el total del día.
CREATE TABLE IF NOT EXISTS entries (
  id INTEGER PRIMARY KEY,
  uid TEXT NOT NULL UNIQUE,             -- lo genera el cliente: evita duplicados y enlaza con Apple Salud
  kind TEXT NOT NULL CHECK (kind IN ('comida','alcohol','agua')),
  meal TEXT CHECK (meal IN ('desayuno','almuerzo','comida','cena','colacion')),
  title TEXT NOT NULL,
  description TEXT,
  date TEXT NOT NULL,                   -- AAAA-MM-DD, hora local
  time TEXT NOT NULL,                   -- HH:MM, hora local
  kcal INTEGER NOT NULL DEFAULT 0,
  protein_g REAL, carbs_g REAL, fat_g REAL,   -- se guardan aunque la interfaz solo muestre kcal
  drinks REAL,                          -- número de bebidas (solo alcohol)
  water_ml INTEGER,                     -- solo agua
  items_json TEXT,                      -- desglose por alimento
  source TEXT NOT NULL DEFAULT 'manual' CHECK (source IN ('foto','texto','manual','atajo','web','frecuente')),
  confidence TEXT CHECK (confidence IN ('alta','media','baja')),
  ai_model TEXT,
  revision INTEGER NOT NULL DEFAULT 1,
  change_seq INTEGER NOT NULL,          -- cursor de sincronización con el iPhone
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  deleted_at TEXT
);
CREATE INDEX IF NOT EXISTS ix_entries_date ON entries(date, deleted_at);
CREATE INDEX IF NOT EXISTS ix_entries_seq ON entries(change_seq);

-- Fotos temporales: se borran del disco pasadas NUTRILIN_PHOTO_HOURS (24 h por defecto).
CREATE TABLE IF NOT EXISTS photos (
  id TEXT PRIMARY KEY,
  entry_uid TEXT,
  mime TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  created_ts INTEGER NOT NULL
);

-- Resumen diario que envía el iPhone desde Apple Salud (el servidor no puede leer Salud directamente).
CREATE TABLE IF NOT EXISTS health_days (
  date TEXT PRIMARY KEY,
  steps INTEGER, active_kcal INTEGER, basal_kcal INTEGER, exercise_min INTEGER,
  sleep_min INTEGER, sleep_deep_min INTEGER, sleep_rem_min INTEGER, sleep_core_min INTEGER, awake_min INTEGER,
  resting_hr REAL, weight_kg REAL,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS ai_log (
  id INTEGER PRIMARY KEY,
  ts TEXT NOT NULL,
  date TEXT NOT NULL,
  kind TEXT NOT NULL,                   -- estimacion | asistente
  model TEXT,
  prompt_tokens INTEGER, output_tokens INTEGER,
  ok INTEGER NOT NULL,
  error TEXT
);

CREATE TABLE IF NOT EXISTS chat_messages (
  id INTEGER PRIMARY KEY,
  ts TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('user','model')),
  text TEXT NOT NULL,
  model TEXT
);

CREATE TABLE IF NOT EXISTS api_sessions (
  token_hash TEXT PRIMARY KEY, device_name TEXT NOT NULL,
  password_version TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS login_attempts (ip TEXT NOT NULL, ts INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS ix_login_attempts ON login_attempts(ip, ts);
"""


def get_db():
    if "db" not in g:
        path = current_app.config["DATABASE"]
        if current_app.config["DEMO_MODE"]:
            from .demo import storage_dir

            path = storage_dir() / "nutrilin.db"
        g.db = sqlite3.connect(path)
        g.db.row_factory = sqlite3.Row
        g.db.execute("PRAGMA foreign_keys = ON")
        g.db.execute("PRAGMA journal_mode = WAL")
    return g.db


def close_db(_exc=None):
    db = g.pop("db", None)
    if db is not None:
        db.close()


def init_db():
    db = get_db()
    db.executescript(SCHEMA)
    db.execute("INSERT OR IGNORE INTO settings (key, value) VALUES ('change_seq', '0')")
    db.commit()


def now_iso():
    return datetime.now().replace(microsecond=0).isoformat(sep=" ")


def next_seq():
    """Número creciente para cada cambio de registros. Se llama dentro de la transacción."""
    db = get_db()
    db.execute("UPDATE settings SET value = CAST(value AS INTEGER) + 1 WHERE key='change_seq'")
    return int(db.execute("SELECT value FROM settings WHERE key='change_seq'").fetchone()[0])


def get_setting(key, default=None):
    row = get_db().execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
    return row["value"] if row else default


def set_setting(key, value):
    get_db().execute(
        "INSERT INTO settings (key, value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        (key, str(value)),
    )
