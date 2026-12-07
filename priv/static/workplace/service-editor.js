export const serviceEditor = {
  mounted() {
    this.active = "main";
    this.setTab = (name, focus = false) => {
      this.active = name;
      for (const tab of this.el.querySelectorAll("[data-service-tab]")) {
        const selected = tab.dataset.serviceTab === name;
        tab.setAttribute("aria-selected", String(selected));
        tab.tabIndex = selected ? 0 : -1;
        if (selected && focus) tab.focus();
      }
      for (const panel of this.el.querySelectorAll("[data-panel]")) panel.hidden = panel.dataset.panel !== name;
    };
    this.onClick = event => {
      const tab = event.target.closest("[data-service-tab]");
      if (tab) this.setTab(tab.dataset.serviceTab);
      const remove = event.target.closest("[data-remove-service-staff]");
      if (remove) {
        const key = remove.dataset.removeServiceStaff;
        const selected = [...this.el.querySelectorAll("[data-staff-key]")].find(el => el.dataset.staffKey === key);
        if (selected) {
          selected.value = remove.dataset.persisted === "true" ? "removed" : "false";
          this.focusPicker = true;
          selected.dispatchEvent(new Event("input", {bubbles: true}));
        }
      }
    };
    this.onKey = event => {
      const tab = event.target.closest("[data-service-tab]");
      if (!tab) return;
      const tabs = [...this.el.querySelectorAll("[data-service-tab]")];
      const index = tabs.indexOf(tab);
      const next = {ArrowRight: (index + 1) % tabs.length, ArrowLeft: (index + tabs.length - 1) % tabs.length, Home: 0, End: tabs.length - 1}[event.key];
      if (next !== undefined) {
        event.preventDefault();
        this.setTab(tabs[next].dataset.serviceTab, true);
      }
    };
    const photo = this.el.querySelector("[data-photo-editor]");
    if (photo) import("../vendor/staff-description.js").then(({mountServicePhoto}) => {
      if (photo.isConnected) this.unmountPhoto = mountServicePhoto(photo);
    });
    this.el.addEventListener("click", this.onClick);
    this.el.addEventListener("keydown", this.onKey);
    this.handleEvent("admin:invalid", ({id}) => {
      if (this.el.closest("form").id !== id) return;
      requestAnimationFrame(() => {
        const error = this.el.querySelector('[role="alert"]:not([hidden]),[aria-invalid="true"]');
        const panel = error?.closest("[data-panel]");
        if (panel) {
          this.setTab(panel.dataset.panel);
          (panel.querySelector('[aria-invalid="true"]') || this.el.querySelector('[aria-selected="true"][role="tab"]'))?.focus();
        }
      });
    });
  },
  updated() {
    this.setTab(this.active);
    if (this.focusPicker) {
      this.focusPicker = false;
      this.el.querySelector('.service-team-picker [role="combobox"]')?.focus();
    }
  },
  destroyed() {
    this.unmountPhoto?.();
    this.el.removeEventListener("click", this.onClick);
    this.el.removeEventListener("keydown", this.onKey);
  }
};
