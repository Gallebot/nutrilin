// Gráficas de resúmenes. Colores por entidad (comida = serie 1, alcohol = serie 2) y un solo eje por gráfica.
(function () {
  var raw = document.getElementById("chart-data");
  if (!raw || typeof Chart === "undefined") return;
  var d = JSON.parse(raw.textContent);
  var css = getComputedStyle(document.documentElement);
  var v = function (name) { return css.getPropertyValue(name).trim(); };
  var food = v("--series-1"), alcohol = v("--series-2"), grid = v("--grid"), ink = v("--muted");
  Chart.defaults.color = ink;
  Chart.defaults.font.family = 'system-ui, -apple-system, "Segoe UI", sans-serif';
  var fmt = function (n) { return Number(n).toLocaleString("es-MX", { maximumFractionDigits: 1 }); };
  var labels = d.series.map(function (p) { return p.label; });
  var yearly = d.period === "year";
  var bar = { borderRadius: 4, borderSkipped: "start", maxBarThickness: 28 };
  var scales = function (stacked, tick) {
    return {
      x: { stacked: stacked, grid: { display: false }, ticks: { autoSkip: true, maxRotation: 0 } },
      y: { stacked: stacked, beginAtZero: true, grid: { color: grid }, border: { display: false }, ticks: { callback: tick || fmt } }
    };
  };
  var base = function (legend, unit) {
    return {
      maintainAspectRatio: false, interaction: { mode: "index", intersect: false },
      plugins: { legend: { display: legend, position: "top", align: "start", labels: { boxWidth: 10, boxHeight: 10 } },
        tooltip: { callbacks: { label: function (c) { return c.dataset.label + ": " + (c.parsed.y === null ? "sin dato" : fmt(c.parsed.y) + unit); } } } }
    };
  };
  var make = function (id, config) { var el = document.getElementById(id); if (el) new Chart(el, config); };
  var pick = function (k, f) { return d.series.map(function (p) { return p[k] === null || p[k] === undefined ? null : (f ? f(p[k]) : p[k]); }); };

  // kcal: comida + alcohol apiladas (en el año, total mensual)
  var foodK = d.series.map(function (p) { return yearly ? p.kcal : p.food_kcal; });
  var alcK = d.series.map(function (p) { return yearly ? null : p.alcohol_kcal; });
  var kcalSets = [Object.assign({ label: yearly ? "kcal totales" : "Comida", data: foodK, backgroundColor: food }, bar)];
  if (!yearly) kcalSets.push(Object.assign({ label: "Alcohol", data: alcK, backgroundColor: alcohol, borderColor: v("--surface"), borderWidth: { bottom: 2 } }, bar));
  make("kcalChart", { type: "bar", data: { labels: labels, datasets: kcalSets }, options: Object.assign(base(!yearly, " kcal"), { scales: scales(true) }) });

  make("drinkChart", { type: "bar", data: { labels: labels, datasets: [Object.assign({ label: "Bebidas", data: pick("drinks"), backgroundColor: alcohol }, bar)] },
    options: Object.assign(base(false, ""), { scales: scales(false) }) });

  make("sleepChart", { type: "bar", data: { labels: labels, datasets: [Object.assign({ label: "Sueño", data: pick("sleep_min", function (m) { return Math.round(m / 6) / 10; }), backgroundColor: food }, bar)] },
    options: Object.assign(base(false, " h"), { scales: scales(false) }) });

  make("stepsChart", { type: "bar", data: { labels: labels, datasets: [Object.assign({ label: yearly ? "Pasos por día (promedio)" : "Pasos", data: pick("steps"), backgroundColor: food }, bar)] },
    options: Object.assign(base(false, ""), { scales: scales(false) }) });

  var wScales = scales(false); wScales.y.beginAtZero = false;
  make("weightChart", { type: "line", data: { labels: labels, datasets: [{ label: "Peso", data: pick("weight_kg"), borderColor: food, backgroundColor: food,
    borderWidth: 2, pointRadius: 4, pointHoverRadius: 6, spanGaps: true, tension: 0 }] }, options: Object.assign(base(false, " kg"), { scales: wScales }) });

  var meals = Object.keys(d.by_meal);
  make("mealChart", { type: "bar", data: { labels: meals.map(function (m) { return d.meal_labels[m]; }),
    datasets: [Object.assign({ label: "kcal", data: meals.map(function (m) { return d.by_meal[m]; }), backgroundColor: food }, bar)] },
    options: Object.assign(base(false, " kcal"), { indexAxis: "y", scales: { x: { beginAtZero: true, grid: { color: grid }, border: { display: false } }, y: { grid: { display: false } } } }) });
})();
