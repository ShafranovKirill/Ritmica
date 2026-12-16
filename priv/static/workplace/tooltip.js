// A single top-layer tooltip also works inside scroll containers, dialogs and popovers.
export function installWorkTooltip() {
  const tip = document.createElement("div");
  tip.id = "work-tooltip";
  tip.className = "work-tooltip";
  tip.popover = "manual";
  tip.setAttribute("role", "tooltip");
  let trigger, timer;

  function close() {
    clearTimeout(timer);
    if (tip.matches(":popover-open")) tip.hidePopover();
    if (trigger) {
      const ids = (trigger.getAttribute("aria-describedby") || "").split(/\s+/).filter(id => id && id !== tip.id);
      if (ids.length) trigger.setAttribute("aria-describedby", ids.join(" "));
      else trigger.removeAttribute("aria-describedby");
    }
    trigger = null;
  }

  function show(el, delay) {
    if (el === trigger && tip.matches(":popover-open")) {
      clearTimeout(timer);
      return;
    }
    close();
    trigger = el;
    timer = setTimeout(() => {
      if (!el.isConnected || (el.closest(".work-sidebar-nav") && !(matchMedia("(min-width:761px)").matches && el.closest(".journal-rail-compact"))) || !el.dataset.tooltip || !el.getClientRects().length) return close();
      (el.closest("dialog:modal") || document.body).append(tip);
      tip.textContent = el.dataset.tooltip;
      tip.showPopover();
      const bounds = el.getBoundingClientRect();
      const {width, height} = tip.getBoundingClientRect();
      const center = bounds.left + bounds.width / 2;
      const left = Math.max(8, Math.min(center - width / 2, innerWidth - width - 8));
      const below = bounds.top < height + 12;
      tip.toggleAttribute("data-below", below);
      tip.style.left = left + "px";
      tip.style.top = (below ? bounds.bottom + 7 : bounds.top - height - 7) + "px";
      tip.style.setProperty("--arrow-x", Math.max(7, Math.min(width - 7, center - left)) + "px");
      el.setAttribute("aria-describedby", [el.getAttribute("aria-describedby"), tip.id].filter(Boolean).join(" "));
    }, delay);
  }

  function anchor(event) {
    return event.composedPath().find(node => node.dataset?.tooltip && !node.matches(".work-nav-disclosure summary, .work-nav-group > a.work-nav-item"));
  }
  document.addEventListener("pointerover", event => {
    if (event.pointerType === "touch") return;
    if (event.target === tip) return clearTimeout(timer);
    const el = anchor(event);
    if (el && !el.contains(event.relatedTarget)) show(el, 350);
  });
  document.addEventListener("pointerout", event => {
    if ((event.target === tip || anchor(event) === trigger) && trigger &&
        !trigger.contains(event.relatedTarget) && event.relatedTarget !== tip) {
      clearTimeout(timer);
      timer = setTimeout(close, 150);
    }
  });
  document.addEventListener("focusin", event => {
    const el = anchor(event);
    if (el && el.matches(":focus-visible")) show(el, 0);
  });
  document.addEventListener("focusout", event => { if (anchor(event) === trigger) close(); });
  document.addEventListener("toggle", event => {
    if (event.target.matches("details.journal-preferences[open]") && trigger && event.target.contains(trigger)) close();
  }, true);
  document.addEventListener("pointerdown", close);
  document.addEventListener("keydown", event => { if (event.key === "Escape") close(); });
  document.addEventListener("scroll", close, true);
  window.addEventListener("resize", close);
  window.addEventListener("phx:page-loading-start", close);
}
