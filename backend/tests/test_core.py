import datetime as dt

import pytest

from app import dates, drinks


@pytest.mark.parametrize("text,title,n,kcal", [
    ("2 mojitos", "Mojito", 2, 440),
    ("dos cervezas", "Cerveza", 2, 300),
    ("una caguama", "Caguama", 1, 400),
    ("3 tequilas", "Tequila", 3, 300),
    ("Michelada", "Michelada", 1, 190),
    ("2 copas de vino tinto", "Vino tinto", 2, 250),
    ("4 mezcales", "Mezcal", 4, 420),
    ("1.5 cervezas", "Cerveza", 1.5, 225),
])
def test_drink_parser(text, title, n, kcal):
    r = drinks.parse(text)
    assert r["title"] == title and r["drinks"] == n and r["kcal"] == kcal


def test_drink_parser_mixed_and_unknown():
    r = drinks.parse("2 cervezas y un tequila")
    assert r["drinks"] == 3 and r["kcal"] == 400 and len(r["items"]) == 2
    assert drinks.parse("3 tacos de pastor") is None
    assert drinks.parse("2 cervezas y unos tacos") is None  # si algo no se reconoce, decide Gemini


def test_periods():
    d = dt.date(2026, 9, 30)  # miércoles
    assert dates.period_bounds("week", d) == (dt.date(2026, 9, 28), dt.date(2026, 10, 4))
    assert dates.period_bounds("month", d) == (dt.date(2026, 9, 1), dt.date(2026, 9, 30))
    assert dates.shift_period("month", dt.date(2026, 1, 1), -1) == dt.date(2025, 12, 1)
    assert dates.period_label("month", dt.date(2026, 9, 1), None) == "septiembre 2026"


def test_meal_for_time():
    from app.entries import meal_for_time
    assert [meal_for_time(t) for t in ("07:30", "11:30", "15:00", "21:00", "02:00")] == [
        "desayuno", "almuerzo", "comida", "cena", "colacion"]
