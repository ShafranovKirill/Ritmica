// Place the library's list in the top layer so a scrolling form or dialog cannot clip it.
export function positionMenu(trigger, list) {
  const box = trigger.getBoundingClientRect();
  const gap = 6;
  const below = window.innerHeight - box.bottom - 2 * gap;
  const above = box.top - 2 * gap;
  const maxHeight = 360;
  // SaladUI can still have the list hidden on first open. Reserve the full
  // menu height until its content can be measured.
  const needed = Math.min(list.scrollHeight || maxHeight, maxHeight);
  const upwards = below < needed && above > below;
  const space = upwards ? above : below;
  Object.assign(list.style, {
    left: box.left + "px", width: box.width + "px",
    top: upwards ? "auto" : (box.bottom + gap) + "px",
    bottom: upwards ? (window.innerHeight - box.top + gap) + "px" : "auto",
    maxHeight: Math.min(maxHeight, Math.max(40, space)) + "px"
  });
}
