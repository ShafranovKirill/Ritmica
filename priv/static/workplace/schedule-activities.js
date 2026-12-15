export function installScheduleActivities(grid) {
  const events = new AbortController();
  const options = {signal: events.signal};
  let active;
  let closeTimer;
  let skipFocus;

  const triggerAt = node => node?.closest?.("[data-activity-trigger]");
  const panelFor = trigger => document.getElementById(trigger.getAttribute("aria-controls"));
  const contains = (activity, node) => !!node && (activity.trigger.contains(node) || activity.panel.contains(node));

  function place({trigger, panel}) {
    const rect = trigger.getBoundingClientRect();
    const margin = 8;
    const gap = 4;
    const viewportWidth = document.documentElement.clientWidth;
    const below = innerHeight - rect.bottom;
    let top = rect.top;
    let left = rect.left;

    if (viewportWidth - rect.right >= panel.offsetWidth + gap + margin) {
      left = rect.right + gap;
      panel.dataset.side = "right";
    } else if (rect.left >= panel.offsetWidth + gap + margin) {
      left = rect.left - panel.offsetWidth - gap;
      panel.dataset.side = "left";
    } else if (panel.offsetHeight + gap <= below || below > rect.top) {
      top = rect.bottom + gap;
      panel.dataset.side = "below";
    } else {
      top = rect.top - panel.offsetHeight - gap;
      panel.dataset.side = "above";
    }

    panel.style.top = Math.max(margin, Math.min(top, innerHeight - panel.offsetHeight - margin)) + "px";
    panel.style.left = Math.max(margin, Math.min(left, viewportWidth - panel.offsetWidth - margin)) + "px";
  }

  function close(restoreFocus = false) {
    if (!active) return;
    const {trigger, panel} = active;
    active = null;
    clearTimeout(closeTimer);
    trigger.setAttribute("aria-expanded", "false");
    if (restoreFocus) skipFocus = trigger;
    if (panel.matches(":popover-open")) panel.hidePopover();
    if (restoreFocus) trigger.focus({preventScroll: true});
    skipFocus = null;
  }

  function open(trigger, viaClick = false) {
    if (!trigger || trigger === skipFocus) return;
    const panel = panelFor(trigger);
    if (!panel) return;
    clearTimeout(closeTimer);

    if (active?.trigger !== trigger || !panel.matches(":popover-open")) {
      close();
      active = {trigger, panel, pinned: false};
      panel.showPopover({source: trigger});
      trigger.setAttribute("aria-expanded", "true");
      place(active);
    }
    if (viaClick) {
      active.pinned = true;
      panel.querySelector("a[href]")?.focus({preventScroll: true});
    }
  }

  grid.addEventListener("pointerover", event => {
    if (event.pointerType !== "mouse" || event.buttons !== 0) return;
    if (active && contains(active, event.target)) {
      clearTimeout(closeTimer);
    } else if (!active?.pinned && !active?.panel.contains(document.activeElement)) {
      open(triggerAt(event.target));
    }
  }, options);

  grid.addEventListener("pointerout", event => {
    if (event.pointerType !== "mouse" || !active || active.pinned ||
        !contains(active, event.target) || contains(active, event.relatedTarget)) return;

    clearTimeout(closeTimer);
    closeTimer = setTimeout(() => {
      if (active && !contains(active, document.activeElement)) close();
    }, 200);
  }, options);

  grid.addEventListener("focusin", event => {
    if (active && contains(active, event.target)) clearTimeout(closeTimer);
    else if (!active?.panel.contains(document.activeElement)) open(triggerAt(event.target));
  }, options);

  grid.addEventListener("focusout", event => {
    if (active && event.relatedTarget && !contains(active, event.relatedTarget)) close();
  }, options);

  grid.addEventListener("click", event => {
    const trigger = triggerAt(event.target);
    if (trigger) open(trigger, true);
  }, options);

  grid.addEventListener("keydown", event => {
    if (active && event.key === "Escape" && contains(active, event.target)) {
      event.preventDefault();
      event.stopPropagation();
      close(true);
    }
  }, options);

  grid.addEventListener("toggle", event => {
    if (active?.panel === event.target && event.newState === "closed") close();
  }, {capture: true, signal: events.signal});

  grid.addEventListener("scroll", () => close(), options);
  window.addEventListener("resize", () => {
    if (active && active.trigger.isConnected) place(active);
  }, options);

  return () => { close(); events.abort(); };
}
