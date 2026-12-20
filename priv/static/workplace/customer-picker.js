export const customerPickerResults = {
  mounted() {
    this.listeners = new AbortController();
    const options = {capture:true, signal:this.listeners.signal};
    const input = () => document.getElementById(this.el.dataset.inputId);
    const inside = target => target === input() || this.el.contains(target);
    const toggle = event => {
      if (event.target === input()) {
        this.dismissed = false;
        this.syncResults();
      } else if (!inside(event.target)) this.close();
    };
    document.addEventListener("focusin", toggle, options);
    document.addEventListener("click", toggle, options);
    const onQueryChange = event => {
      if (event.target !== input()) return;
      this.dismissed = false;
      this.pendingQuery = event.target.value.trim();
      this.syncResults();
    };
    document.addEventListener("input", onQueryChange, options);
    document.addEventListener("keydown", event => {
      if (!inside(event.target)) return;
      if (event.key === "Escape" && this.el.matches(":popover-open")) {
        event.preventDefault();
        event.stopPropagation();
        input()?.focus({preventScroll:true});
        this.dismissed = true;
        this.close();
      } else if (event.key === "ArrowDown" && event.target === input()) {
        this.dismissed = false;
        this.syncResults();
        if (this.el.matches(":popover-open")) {
          event.preventDefault();
          this.el.querySelector("button:enabled")?.focus();
        }
      }
    }, options);
    this.el.addEventListener("click", event => {
      if (!this.ready()) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
    }, options);
    const reposition = event => {
      if (this.el.matches(":popover-open") && !this.el.contains(event.target)) this.position();
    };
    window.addEventListener("resize", reposition, options);
    document.addEventListener("scroll", reposition, options);
    this.syncResults();
  },
  updated() { this.syncResults(); },
  reconnected() { this.syncResults(); },
  destroyed() { this.listeners.abort(); },
  ready() {
    const {inputId, query, resultsReady} = this.el.dataset;
    const input = document.getElementById(inputId);
    // Keep an unacknowledged query across LiveView patches with earlier replies.
    if (this.pendingQuery === query) this.pendingQuery = undefined;
    return resultsReady === "true" && input?.value.trim() === query &&
      (this.pendingQuery === undefined || this.pendingQuery === query);
  },
  close() {
    if (this.el.matches(":popover-open")) this.el.hidePopover();
  },
  syncResults() {
    const input = document.getElementById(this.el.dataset.inputId);
    this.el.hidden = !this.ready();
    if (this.dismissed || this.el.hidden || !(input === document.activeElement || this.el.contains(document.activeElement))) {
      this.close();
      return;
    }
    if (!this.el.matches(":popover-open")) {
      this.el.showPopover();
      this.el.querySelector(".customer-picker-options").scrollTop = 0;
    }
    this.position();
  },
  position() {
    const input = document.getElementById(this.el.dataset.inputId);
    if (!input) return this.close();
    const rect = input.getBoundingClientRect();
    if (rect.bottom <= 0 || rect.top >= innerHeight) return this.close();
    const width = Math.min(innerWidth - 16, Math.max(rect.width, 288));
    const below = innerHeight - rect.bottom - 12;
    const above = rect.top - 12;
    const flip = below < 240 && above > below;
    Object.assign(this.el.style, {
      width: width + "px",
      left: Math.max(8, Math.min(rect.left, innerWidth - width - 8)) + "px",
      maxHeight: Math.min(320, flip ? above : below) + "px",
      top: flip ? "auto" : rect.bottom + 4 + "px",
      bottom: flip ? innerHeight - rect.top + 4 + "px" : "auto"
    });
  }
};
