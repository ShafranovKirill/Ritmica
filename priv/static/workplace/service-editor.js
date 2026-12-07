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
      if (remove || event.target.closest("[data-add-service-staff]")) {
        const key = remove?.dataset.removeServiceStaff || new FormData(this.el.closest("form")).get("staff_picker");
        const selected = [...this.el.querySelectorAll("[data-staff-key]")].find(el => el.dataset.staffKey === key);
        if (selected) {
          selected.value = String(!remove);
          selected.dispatchEvent(new Event("input", {bubbles: true}));
        }
      }
      if (event.target.closest("[data-remove-service-photo]")) {
        this.photoVersion++;
        this.el.querySelector("[data-service-photo]").value = "";
        this.updatePhoto("");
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
    this.photoVersion = 0;
    this.updatePhoto = value => {
      const input = this.el.querySelector('[name="photo_data"]');
      input.value = value;
      input.dispatchEvent(new Event("input", {bubbles: true}));
    };
    this.onPhoto = event => {
      const input = event.target;
      if (!input.matches("[data-service-photo]")) return;
      const file = input.files[0];
      if (!file) return;
      const version = ++this.photoVersion;
      const error = this.el.querySelector("[data-photo-error]");
      error.hidden = file.size <= 512000 && ["image/jpeg","image/png","image/webp"].includes(file.type);
      if (!error.hidden) { input.value = ""; return; }
      const reader = new FileReader();
      reader.onload = () => { if (version === this.photoVersion) this.updatePhoto(reader.result); };
      reader.onerror = () => { error.hidden = false; };
      reader.readAsDataURL(file);
    };
    this.el.addEventListener("click", this.onClick);
    this.el.addEventListener("keydown", this.onKey);
    this.el.addEventListener("change", this.onPhoto);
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
  updated() { this.setTab(this.active); },
  destroyed() {
    this.photoVersion++;
    this.el.removeEventListener("click", this.onClick);
    this.el.removeEventListener("keydown", this.onKey);
    this.el.removeEventListener("change", this.onPhoto);
  }
};
