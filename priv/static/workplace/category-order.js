import {sortableOrder} from "./sortable-order.js";

export const categoryOrder = sortableOrder({
  rows: "[data-category]",
  handle: "[data-category-grip]",
  move(hook, row, target) {
    hook.pushEvent("move-category", {source: row.dataset.category, target: target.dataset.category});
  }
});

const spaces = sortableOrder({
  rows: "[data-space]",
  handle: "[data-space-grip]",
  move(hook, row, target) {
    hook.pushEventTo(hook.el, "move", {source: row.dataset.space, target: target.dataset.space},
      () => document.getElementById(row.id)?.querySelector("[data-space-grip]")?.focus());
  }
});

export const spaceOrder = {
  ...spaces,
  mounted() {
    this.handleEvent("spaces:focus", ({id, sync}) => requestAnimationFrame(() => {
      const target = document.getElementById(id);
      const section = this.el.closest(".space-settings");
      if (!section) return;
      if (sync) {
        const field = this.el.closest("form")?.querySelector('input[name="space_order[]"], input[name=creation_key]');
        field?.dispatchEvent(new Event("input", {bubbles: true}));
      }
      const visibleTarget = section.contains(target) && target.getClientRects().length;
      (visibleTarget ? target : section.querySelector("#add-space"))?.focus();
    }));
    this.handleEvent("spaces:invalid", () => requestAnimationFrame(() =>
      this.el.closest("form")?.querySelector('[aria-invalid="true"]')?.focus()));
    spaces.mounted.call(this);
  }
};
