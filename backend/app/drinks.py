"""Bebidas alcohólicas comunes en México con kcal por porción típica.

Resolver "2 cervezas" o "una caguama" localmente ahorra llamadas a Gemini. Si la bebida no está en la tabla,
la estimación pasa a Gemini.
"""
import re
import unicodedata

# nombre visible, kcal por porción, alias (sin acentos, singular)
DRINKS = [
    ("Cerveza", 150, ("cerveza", "chela", "cheve", "birra", "lata de cerveza", "tecate", "corona", "modelo", "victoria", "indio", "xx", "heineken", "pacifico")),
    ("Cerveza light", 100, ("cerveza light", "light", "ultra", "michelob ultra", "tecate light", "corona light")),
    ("Caguama", 400, ("caguama", "caguamon", "ballena")),
    ("Michelada", 190, ("michelada", "chelada", "cubana", "clamato preparado")),
    ("Tequila", 100, ("tequila", "caballito", "caballito de tequila", "shot de tequila")),
    ("Mezcal", 105, ("mezcal", "caballito de mezcal")),
    ("Paloma", 190, ("paloma",)),
    ("Cantarito", 250, ("cantarito",)),
    ("Margarita", 280, ("margarita", "margarita de limon", "margarita frozen")),
    ("Mojito", 220, ("mojito",)),
    ("Cuba libre", 200, ("cuba", "cuba libre", "cubata", "bacardi con coca", "ron con coca")),
    ("Ron", 100, ("ron", "shot de ron")),
    ("Vodka", 100, ("vodka", "shot de vodka")),
    ("Whisky", 105, ("whisky", "whiskey", "wiski")),
    ("Whisky con refresco", 190, ("whisky con coca", "whisky con refresco", "jaibol")),
    ("Gin tonic", 170, ("gin", "gin tonic", "gintonic")),
    ("Piña colada", 450, ("pina colada", "pinacolada")),
    ("Carajillo", 200, ("carajillo",)),
    ("Vino tinto", 125, ("vino", "vino tinto", "copa de vino", "copa de vino tinto")),
    ("Vino blanco", 120, ("vino blanco", "copa de vino blanco")),
    ("Vino rosado", 120, ("vino rosado", "rosado")),
    ("Sangría", 170, ("sangria",)),
    ("Clericot", 160, ("clericot",)),
    ("Pulque", 150, ("pulque", "curado")),
    ("Seltzer", 100, ("seltzer", "hard seltzer", "white claw")),
    ("Brandy", 105, ("brandy", "torres")),
    ("Licor de café", 160, ("kahlua", "licor de cafe")),
    ("Baileys", 150, ("baileys", "crema irlandesa")),
    ("Sake", 135, ("sake",)),
    ("Champaña", 90, ("champana", "champagne", "espumoso", "prosecco", "cava")),
]

NUMBER_WORDS = {
    "un": 1, "una": 1, "uno": 1, "media": 0.5, "medio": 0.5, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5,
    "seis": 6, "siete": 7, "ocho": 8, "nueve": 9, "diez": 10, "par": 2, "un par de": 2, "doce": 12,
}


def normalize(text):
    text = unicodedata.normalize("NFD", (text or "").lower())
    text = "".join(ch for ch in text if unicodedata.category(ch) != "Mn")
    return re.sub(r"\s+", " ", re.sub(r"[^a-z0-9., ]", " ", text)).strip()


def _singular(word):
    for suffix, repl in (("ones", "on"), ("es", ""), ("s", "")):
        if word.endswith(suffix) and len(word) > len(suffix) + 2:
            candidate = word[: -len(suffix)] + repl
            return candidate
    return word


_ALIASES = {}
for _name, _kcal, _aliases in DRINKS:
    for _alias in _aliases:
        _ALIASES[_alias] = (_name, _kcal)


def _lookup(phrase):
    phrase = phrase.strip()
    if phrase in _ALIASES:
        return _ALIASES[phrase]
    singular = " ".join(_singular(w) for w in phrase.split())
    if singular in _ALIASES:
        return _ALIASES[singular]
    # "cervezas modelo", "mojitos de fresa": probar la primera palabra o el primer par de palabras
    words = singular.split()
    for n in (2, 1):
        head = " ".join(words[:n])
        if head in _ALIASES:
            return _ALIASES[head]
    return None


def parse(text):
    """'2 mojitos' → {'title': 'Mojito', 'drinks': 2, 'kcal': 440, 'unit_kcal': 220}. None si no se reconoce.

    Admite varias bebidas separadas por coma o "y": '2 cervezas y un tequila'. Todas deben reconocerse.
    """
    clean = normalize(text)
    if not clean:
        return None
    parts = [p.strip() for p in re.split(r",| y | e |\+", clean) if p.strip()]
    found = []
    for part in parts:
        qty = 1.0
        m = re.match(r"^(\d+(?:[.,]\d+)?)\s*(?:x\s*)?(.*)$", part)
        if m:
            qty = float(m.group(1).replace(",", "."))
            part = m.group(2)
        else:
            for word, value in sorted(NUMBER_WORDS.items(), key=lambda kv: -len(kv[0])):
                if part == word or part.startswith(word + " "):
                    qty = float(value)
                    part = part[len(word):].strip()
                    break
        part = re.sub(r"^(de |del |copas? de |vasos? de |latas? de |botellas? de |tarros? de )", "", part).strip()
        hit = _lookup(part)
        if not hit or not 0 < qty <= 50:
            return None
        found.append((hit[0], hit[1], qty))
    if not found:
        return None
    drinks = sum(q for _, _, q in found)
    kcal = round(sum(k * q for _, k, q in found))
    if len(found) == 1:
        name, unit, qty = found[0]
        title = name
    else:
        title = ", ".join(f"{_qty(q)} {n.lower()}" for n, _, q in found)
        unit = round(kcal / drinks) if drinks else 0
    items = [{"name": n, "portion": f"{_qty(q)} porción(es)", "kcal": round(k * q)} for n, k, q in found]
    return {"title": title, "drinks": drinks, "kcal": kcal, "unit_kcal": unit, "items": items}


def _qty(q):
    return str(int(q)) if float(q).is_integer() else str(q)
