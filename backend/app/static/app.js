// Confirmaciones y anchos de barra (sin scripts ni estilos en línea por la CSP).
document.addEventListener("click", function (e) {
  var b = e.target.closest("[data-confirm]");
  if (b && !window.confirm(b.getAttribute("data-confirm"))) e.preventDefault();
});
document.querySelectorAll(".bar i[data-w]").forEach(function (el) { el.style.width = el.dataset.w + "%"; });
document.querySelectorAll(".bar b[data-l]").forEach(function (el) { el.style.left = el.dataset.l + "%"; });
