import {sortableOrder} from "./sortable-order.js";

export const dashboardOrder = sortableOrder({
  rows: '[data-enabled="true"]',
  handle: "[data-layout-grip]",
  move(hook, row, target) {
    hook.pushEventTo(hook.el, "drop", {
      kind: hook.el.dataset.kind,
      item: row.dataset.layoutItem,
      target: target.dataset.layoutItem
    });
  }
});
