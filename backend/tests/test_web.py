import io
import re

from conftest import JPEG, PASSWORD


def login(client):
    page = client.get("/login")
    csrf = re.search(rb'name="csrf" value="([^"]+)"', page.data).group(1).decode()
    r = client.post("/login", data={"password": PASSWORD, "csrf": csrf})
    assert r.status_code == 302
    page = client.get("/")  # la sesión se renueva al entrar: se usa el token nuevo
    return re.search(rb'name="csrf" value="([^"]+)"', page.data).group(1).decode()


def test_redirects_to_login(client):
    r = client.get("/")
    assert r.status_code == 302 and "/login" in r.headers["Location"]


def test_csrf_required(client):
    assert client.post("/login", data={"password": PASSWORD}).status_code == 400


def test_pages_render(client):
    login(client)
    for url in ("/", "/?fecha=2026-09-28", "/resumen?periodo=day", "/resumen?periodo=week", "/resumen?periodo=month",
                "/resumen?periodo=year", "/salud", "/asistente"):
        r = client.get(url)
        assert r.status_code == 200, url


def test_estimate_confirm_save_edit_delete(client, gemini):
    csrf = login(client)
    r = client.post("/estimar", data={"csrf": csrf, "text": "3 tacos", "meal": "cena", "date": "2026-09-28",
                                      "photo": (io.BytesIO(JPEG), "t.jpg")}, content_type="multipart/form-data")
    assert r.status_code == 200 and b"Revisa la estimaci" in r.data
    form = dict(re.findall(rb'<input type="hidden" name="([a-z_]+)" value="([^"]*)"', r.data))
    form = {k.decode(): v.decode().replace("&#34;", '"').replace("&quot;", '"') for k, v in form.items()}
    form.update(title="Tacos de pastor", kcal="480", meal="cena", time="21:00")
    r = client.post("/guardar", data=form)
    assert r.status_code == 302
    day = client.get("/?fecha=2026-09-28").data.decode()
    assert "Tacos de pastor" in day and "480" in day and "foto" in day
    uid = form["uid"]
    r = client.post(f"/registro/{uid}", data={"csrf": csrf, "title": "Tacos", "kcal": "500", "meal": "cena",
                                             "date": "2026-09-28", "time": "21:00"})
    assert r.status_code == 302 and "500" in client.get("/?fecha=2026-09-28").data.decode()
    client.post(f"/registro/{uid}", data={"csrf": csrf, "action": "delete"})
    assert "Tacos" not in client.get("/?fecha=2026-09-28").data.decode()


def test_quick_water_and_csv(client):
    csrf = login(client)
    client.post("/rapido", data={"csrf": csrf, "water_ml": "500", "date": "2026-09-28"})
    assert "500" in client.get("/?fecha=2026-09-28").data.decode()
    csv = client.get("/exportar").data.decode("utf-8-sig")
    assert csv.splitlines()[0].startswith("fecha,hora,tipo") and "agua" in csv


def test_assistant_web(client, gemini):
    csrf = login(client)
    gemini["replies"].append("Esta semana registraste 3 días.")
    client.post("/asistente", data={"csrf": csrf, "question": "¿Cómo voy?"})
    assert "Esta semana registraste 3 días." in client.get("/asistente").data.decode()
