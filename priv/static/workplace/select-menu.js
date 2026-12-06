// Place the library's list in the top layer so a scrolling form or dialog cannot clip it.
export function positionMenu(trigger, list) {
  const box = trigger.getBoundingClientRect();
  const gap = 6;
  const below = window.innerHeight - box.bottom - gap;
  const above = box.top - gap;
  const upwards = below < Math.min(list.scrollHeight, 260) && above > below;
  const space = upwards ? above : below;
  Object.assign(list.style, {
    left: box.left + "px", width: box.width + "px",
    top: upwards ? "auto" : (box.bottom + gap) + "px",
    bottom: upwards ? (window.innerHeight - box.top + gap) + "px" : "auto",
    maxHeight: Math.min(360, Math.max(40, space - gap)) + "px"
  });
}
