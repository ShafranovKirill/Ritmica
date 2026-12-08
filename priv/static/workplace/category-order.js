import {sortableOrder} from "./sortable-order.js";

export const categoryOrder = sortableOrder({
  rows: "[data-category]",
  handle: "[data-category-grip]",
  move(hook, row, target) {
    hook.pushEvent("move-category", {source: row.dataset.category, target: target.dataset.category});
  }
});
