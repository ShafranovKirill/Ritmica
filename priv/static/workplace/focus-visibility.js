(() => {
  const root = document.documentElement;
  if (root.hasAttribute("data-ritmica-focus")) return;

  root.dataset.ritmicaFocus = "pointer";
  window.addEventListener("keydown", event => {
    if (event.key === "Tab") root.dataset.ritmicaFocus = "keyboard";
  }, true);
  window.addEventListener("pointerdown", () => {
    root.dataset.ritmicaFocus = "pointer";
  }, {capture: true, passive: true});
})();
