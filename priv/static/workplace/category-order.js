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
    this.handleEvent("spaces:focus", ({id}) => requestAnimationFrame(() => document.getElementById(id)?.focus()));
    this.handleEvent("spaces:invalid", () => requestAnimationFrame(() =>
      this.el.closest("form")?.querySelector('[aria-invalid="true"]')?.focus()));
    spaces.mounted.call(this);
  }
};
