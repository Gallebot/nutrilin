"""Datos ficticios para las gráficas y el registro de Nutrilin."""
import datetime as dt
import random
import uuid

from . import entries, stats
from .dates import today

FOODS = {
    "desayuno": [("Chilaquiles verdes con huevo", 650), ("Huevos a la mexicana con frijoles", 480), ("Molletes", 520),
                 ("Café con pan dulce", 380), ("Avena con plátano", 320)],
    "almuerzo": [("Fruta con yogur", 220), ("Torta de jamón", 450)],
    "comida": [("Tacos de guisado (3)", 620), ("Pollo en mole con arroz", 780), ("Caldo de res", 450), ("Enchiladas suizas", 720),
               ("Sushi empanizado", 860), ("Arroz chino con pollo agridulce", 820), ("Milanesa con ensalada", 640)],
    "cena": [("Quesadillas (2)", 420), ("Tacos de pastor (4)", 600), ("Cereal con leche", 300), ("Sándwich", 380)],
    "colacion": [("Palomitas", 200), ("Galletas", 180)],
}
DRINKS = [("Cerveza", 150), ("Mojito", 220), ("Tequila", 100), ("Michelada", 190)]


def seed():
    """Registra los últimos 90 días dentro de la transacción del llamante."""
    rnd = random.Random(7)
    end = today()
    for i in range(90):
        d = end - dt.timedelta(days=i)
        for meal, hour in (("desayuno", 8), ("comida", 15), ("cena", 21), ("almuerzo", 12), ("colacion", 18)):
            if meal in ("almuerzo", "colacion") and rnd.random() < 0.6:
                continue
            title, kcal = rnd.choice(FOODS[meal])
            values = entries.clean({"uid": uuid.uuid4().hex, "kind": "comida", "meal": meal, "title": title,
                                    "date": d.isoformat(), "time": f"{hour:02d}:{rnd.randint(0, 59):02d}",
                                    "kcal": int(kcal * rnd.uniform(0.85, 1.15)), "protein_g": kcal * 0.05,
                                    "carbs_g": kcal * 0.1, "fat_g": kcal * 0.04, "source": rnd.choice(["foto", "texto"]),
                                    "confidence": rnd.choice(["alta", "media"])})
            entries.create(values)
        if d.weekday() in (4, 5) and rnd.random() < 0.7:
            title, kcal = rnd.choice(DRINKS)
            n = rnd.choice([1, 2, 2, 3])
            entries.create(entries.clean({"uid": uuid.uuid4().hex, "kind": "alcohol", "title": title, "drinks": n,
                                          "kcal": kcal * n, "date": d.isoformat(), "time": "22:00", "source": "texto"}))
        for _ in range(rnd.randint(2, 5)):
            entries.create(entries.clean({"uid": uuid.uuid4().hex, "kind": "agua", "title": "Agua", "water_ml": 500,
                                          "date": d.isoformat(), "time": "11:00", "source": "atajo"}))
        sleep = rnd.randint(330, 480)
        stats.upsert_health([{"date": d.isoformat(), "steps": rnd.randint(3500, 13000), "active_kcal": rnd.randint(250, 750),
                              "basal_kcal": rnd.randint(1680, 1760), "exercise_min": rnd.randint(5, 60),
                              "sleep_min": sleep, "sleep_deep_min": sleep // 7, "sleep_rem_min": sleep // 5,
                              "sleep_core_min": sleep // 2, "awake_min": rnd.randint(10, 40),
                              "resting_hr": rnd.randint(56, 66),
                              "weight_kg": round(82 - i * -0.01 + rnd.uniform(-0.3, 0.3), 1) if i % 4 == 0 else None}])
