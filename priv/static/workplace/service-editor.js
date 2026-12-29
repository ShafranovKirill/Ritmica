export const serviceEditor = {
  mounted() {
    this.onClick = event => {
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
    this.el.addEventListener("click", this.onClick);
  },
  updated() {
    if (this.focusPicker) {
      this.focusPicker = false;
      this.el.querySelector('.service-team-picker [role="combobox"]')?.focus();
    }
  },
  destroyed() {
    this.el.removeEventListener("click", this.onClick);
  }
};
