export const journalFilterMenu = {
  mounted() {
    const all = this.el.querySelector('[name="all"]');
    const options = () => Array.from(this.el.querySelectorAll('[name="ids[]"]'));
    this.el.addEventListener("beforetoggle", event => {
      if (event.newState !== "open") return;
      const applied = new Set(this.el.dataset.applied.split(",").filter(Boolean));
      all.checked = applied.size === 0;
      for (const input of options()) input.checked = applied.has(input.value);
    });
    this.el.addEventListener("change", event => {
      if (event.target === all) {
        for (const input of options()) input.checked = false;
      }
      all.checked = !options().some(input => input.checked);
    });
    this.el.addEventListener("submit", () => {
      this.el.hidePopover();
      document.querySelector(`[popovertarget="${this.el.id}"]`)?.focus();
    });
  }
};
