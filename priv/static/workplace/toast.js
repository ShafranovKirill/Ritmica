const openToasts = new Set();

function stackToasts() {
  if (!openToasts.size) return;
  const actions = document.querySelectorAll("dialog[open] .work-primary, .booking-primary, button[type=submit], :focus-visible");
  const height = Array.from(openToasts).reduce((sum, toast) => sum + toast.offsetHeight + 8, 0);
  const above = Array.from(actions).some(action => {
    if (action.closest(".ritmica-toast")) return false;
    const rect = action.getBoundingClientRect();
    return rect.bottom > innerHeight - height - 24 && rect.top < innerHeight;
  });
  let offset = 0;
  for (const toast of Array.from(openToasts).reverse()) {
    toast.toggleAttribute("data-above", above);
    toast.style.setProperty("--toast-offset", offset + "px");
    offset += toast.offsetHeight + 8;
  }
}

class RitmicaToast extends HTMLElement {
  connectedCallback() {
    this.events = new AbortController();
    const options = {signal: this.events.signal};
    this.addEventListener("click", event => {
      if (event.target.closest("[data-toast-close]")) this.dismiss();
    }, options);
    for (const event of ["pointerenter", "pointerleave", "focusin", "focusout"]) {
      this.addEventListener(event, () => queueMicrotask(() => this.schedule()), options);
    }
    window.addEventListener("resize", stackToasts, options);
    document.addEventListener("focusin", stackToasts, options);
    document.addEventListener("scroll", stackToasts, {...options, capture:true});
    document.addEventListener("visibilitychange", () => this.schedule(), options);
    this.observer = new MutationObserver(() => this.present());
    this.observer.observe(this, {childList:true, characterData:true, subtree:true, attributes:true, attributeFilter:["phx-value-token","phx-value-event"]});
    this.resize = new ResizeObserver(stackToasts);
    this.resize.observe(this);
    queueMicrotask(() => this.present());
  }

  present() {
    if (!this.isConnected) return;
    const message = this.querySelector("[data-toast-message]")?.textContent.trim();
    if (!message) {
      this.dismiss();
      return;
    }
    // A LiveView can report the same outcome in both its page and its open dialog.
    const action = "button:not([data-toast-close]),a";
    if (!this.querySelector(action)) {
      for (const other of openToasts) {
        if (other === this || other.querySelector(action)) continue;
        if (other.querySelector("[data-toast-message]")?.textContent.trim() !== message) continue;
        if (other.closest("dialog:modal") && !this.closest("dialog:modal")) return;
        other.dismiss();
      }
    }
    if (!this.matches(":popover-open")) {
      this.previousFocus = document.activeElement;
      this.showPopover();
    }
    openToasts.add(this);
    stackToasts();
    this.schedule();
  }

  schedule() {
    clearTimeout(this.timer);
    if (!this.isConnected || !this.matches(":popover-open") || document.hidden || this.matches(":hover,:focus-within")) return;
    const actionable = this.querySelector("button:not([data-toast-close]),a");
    this.timer = setTimeout(() => {
      const close = this.querySelector("[data-toast-close]");
      if (close?.hasAttribute("phx-click")) close.click();
      else this.dismiss();
    }, actionable ? 30000 : 6000);
  }

  dismiss() {
    clearTimeout(this.timer);
    const restoreFocus = this.contains(document.activeElement);
    if (this.matches(":popover-open")) this.hidePopover();
    openToasts.delete(this);
    stackToasts();
    if (restoreFocus && this.previousFocus?.isConnected) this.previousFocus.focus({preventScroll:true});
  }

  disconnectedCallback() {
    this.events.abort();
    this.observer.disconnect();
    this.resize.disconnect();
    clearTimeout(this.timer);
    openToasts.delete(this);
    stackToasts();
  }
}

await window.ritmicaWorkplaceReady;
customElements.define("ritmica-toast", RitmicaToast);
