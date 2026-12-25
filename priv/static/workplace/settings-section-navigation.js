export const settingsSectionNavigation = {
  mounted() {
    this.toggle = this.el.querySelector("button");
    this.links = this.el.querySelector(".settings-section-links");
    this.listeners = new AbortController();
    const options = {signal: this.listeners.signal};

    this.links.addEventListener("toggle", () => {
      const open = this.links.matches(":popover-open");
      this.toggle.setAttribute("aria-expanded", String(open));
      if (open) this.links.querySelector("[aria-current=page]")?.focus({preventScroll: true});
    }, options);

    this.links.addEventListener("keydown", event => {
      if (!this.links.matches(":popover-open")) return;
      const links = [...this.links.querySelectorAll("a[href]")];
      const index = links.indexOf(document.activeElement);
      const keys = {
        ArrowDown: (index + 1) % links.length,
        ArrowUp: (index - 1 + links.length) % links.length,
        Home: 0,
        End: links.length - 1
      };
      if (!Object.hasOwn(keys, event.key)) return;
      event.preventDefault();
      links[keys[event.key]]?.focus({preventScroll: true});
    }, options);

    this.sync();
    this.observer = new ResizeObserver(() => this.sync());
    this.observer.observe(this.el.closest(".settings-section-container"));
  },

  updated() {
    this.sync();
  },

  sync() {
    const compact = getComputedStyle(this.toggle).display !== "none";
    if (compact) {
      if (!this.links.hasAttribute("popover")) this.links.setAttribute("popover", "auto");
    } else if (this.links.hasAttribute("popover")) {
      const returnFocus = this.links.matches(":popover-open") || document.activeElement === this.toggle;
      if (this.links.matches(":popover-open")) this.links.hidePopover();
      this.links.removeAttribute("popover");
      if (returnFocus) this.links.querySelector("[aria-current=page]")?.focus({preventScroll: true});
    }
    this.toggle.setAttribute("aria-expanded", String(this.links.matches(":popover-open")));
  },

  destroyed() {
    this.listeners.abort();
    this.observer.disconnect();
  }
};
