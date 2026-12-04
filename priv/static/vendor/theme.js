(() => {
  const root = document.documentElement;
  const key = "ritmica.admin.theme";
  const setTheme = (value) => {
    root.dataset.theme = value === "dark" ? "dark" : "light";
    for (const button of document.querySelectorAll("[data-theme-toggle]")) {
      button.setAttribute("aria-pressed", String(root.dataset.theme === "dark"));
    }
  };

  let initial = "light";
  try { initial = localStorage.getItem(key); } catch { /* Storage can be disabled. */ }
  setTheme(initial);
  document.addEventListener("DOMContentLoaded", () => setTheme(root.dataset.theme));
  window.addEventListener("storage", event => {
    if (event.key === key || event.key === null) setTheme(event.newValue);
  });
  document.addEventListener("click", event => {
    if (event.target.closest("[data-theme-toggle]")) {
      setTheme(root.dataset.theme === "dark" ? "light" : "dark");
      try { localStorage.setItem(key, root.dataset.theme); } catch { /* Use the session choice. */ }
    }
  });
  window.addEventListener("phx:page-loading-stop", () => setTheme(root.dataset.theme));
})();
