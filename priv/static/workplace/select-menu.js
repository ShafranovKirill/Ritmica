// Place the library's list in the top layer so a scrolling form or dialog cannot clip it.
export function positionMenu(trigger, list, minWidth = 0) {
  const box = trigger.getBoundingClientRect();
  const gap = 6;
  const width = Math.min(window.innerWidth - 2 * gap, trigger.closest(".list-sort") ? 240 : Math.max(minWidth, box.width));
  const left = Math.max(gap, Math.min(box.left, window.innerWidth - gap - width));
  const below = window.innerHeight - box.bottom - 2 * gap;
  const above = box.top - 2 * gap;
  const maxHeight = 360;
  // SaladUI can still have the list hidden on first open. Reserve the full
  // menu height until its content can be measured.
  const needed = Math.min(list.scrollHeight || maxHeight, maxHeight);
  const upwards = below < needed && above > below;
  const space = upwards ? above : below;
  Object.assign(list.style, {
    left: left + "px", width: width + "px",
    top: upwards ? "auto" : (box.bottom + gap) + "px",
    bottom: upwards ? (window.innerHeight - box.top + gap) + "px" : "auto",
    maxHeight: Math.min(maxHeight, Math.max(40, space)) + "px"
  });
}
