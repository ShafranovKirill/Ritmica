(() => {
  const key = "ritmica.admin.theme";
  const system = window.matchMedia("(prefers-color-scheme: dark)");
  let mode = "system";

  function apply(value) {
    mode = value === "dark" || value === "light" ? value : "system";
    document.documentElement.dataset.theme = mode === "system" ? (system.matches ? "dark" : "light") : mode;
    for (const button of document.querySelectorAll("[data-theme-mode]")) {
      button.setAttribute("aria-pressed", String(button.dataset.themeMode === mode));
    }
  }

  try { apply(localStorage.getItem(key)); } catch { apply(mode); }
  system.addEventListener("change", () => { if (mode === "system") apply(mode); });
  document.addEventListener("DOMContentLoaded", () => apply(mode));
  window.addEventListener("phx:page-loading-stop", () => apply(mode));
  window.addEventListener("storage", event => {
    if (event.key === key || event.key === null) apply(event.newValue);
  });
  document.addEventListener("click", event => {
    const button = event.target.closest("[data-theme-mode]");
    if (!button) return;
    apply(button.dataset.themeMode);
    try { localStorage.setItem(key, mode); } catch { /* Keep the choice for this page. */ }
  });
})();
