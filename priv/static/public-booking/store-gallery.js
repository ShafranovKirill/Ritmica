import {action, icon, node} from "./dom.js";

export function galleryKeys(element, move) {
  element.addEventListener("keydown", event => {
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
    event.preventDefault();
    move(event.key === "ArrowLeft" ? -1 : 1);
  });
}

export function gallerySwipe(element, move) {
  let start;
  let swiped = false;
  element.addEventListener("pointerdown", event => {
    swiped = false;
    if (event.isPrimary && event.pointerType === "touch") {
      start = {id: event.pointerId, x: event.clientX, y: event.clientY};
    }
  });
  element.addEventListener("pointercancel", () => { start = null; });
  element.addEventListener("pointerup", event => {
    if (start?.id !== event.pointerId) return;
    const dx = event.clientX - start.x;
    const dy = event.clientY - start.y;
    start = null;
    if (Math.abs(dx) < 40 || Math.abs(dx) < 1.5 * Math.abs(dy)) return;
    swiped = true;
    move(dx < 0 ? 1 : -1);
  });
  element.addEventListener("click", event => {
    if (!swiped || event.detail === 0) return;
    swiped = false;
    event.preventDefault();
    event.stopPropagation();
  }, {capture: true});
}

export function galleryArrows({previousLabel, nextLabel, move}) {
  const arrow = (delta, symbol, label) => action(icon(symbol), () => move(delta), {
    class: "booking-button store-gallery-arrow store-gallery-arrow-" + symbol,
    "aria-label": label
  });
  const previous = arrow(-1, "previous", previousLabel);
  const next = arrow(1, "next", nextLabel);
  return {
    elements: [previous, next],
    update(index, count) {
      const focused = document.activeElement;
      previous.hidden = index === 0;
      next.hidden = index === count - 1;
      if (focused === previous && previous.hidden) next.focus({preventScroll: true});
      if (focused === next && next.hidden) previous.focus({preventScroll: true});
    }
  };
}

export function photoCarousel({photos, label, openLabel, previousLabel, nextLabel, onOpen}) {
  if (!photos.length) return null;

  const picture = node("img", {alt: "", draggable: "false", decoding: "async"});
  const open = action(picture, event => onOpen(index, event.currentTarget), {
    class: "booking-button store-gallery-open", "aria-haspopup": "dialog"
  });
  const multiple = photos.length > 1;
  const arrows = multiple && galleryArrows({previousLabel, nextLabel, move});
  const status = node("span", {class: "store-gallery-status", role: "status"});
  const dots = photos.map(() => node("span"));
  let index = 0;
  const position = () => (index + 1) + " / " + photos.length;
  function show() {
    picture.hidden = false;
    picture.src = photos[index].data;
    open.setAttribute("aria-label", openLabel + " " + position());
    dots.forEach((dot, i) => dot.classList.toggle("current", index === i));
    if (arrows) arrows.update(index, photos.length);
  }
  function move(delta) {
    const next = index + delta;
    if (next < 0 || next >= photos.length) return;
    index = next;
    show();
    status.textContent = label + " " + position();
  }
  const frame = node("div", {class: "store-gallery-frame"}, [open, arrows && arrows.elements]);
  const gallery = node("section", {class: "store-gallery", "aria-label": label}, [
    frame,
    multiple && node("div", {class: "store-gallery-dots", "aria-hidden": "true"}, dots),
    status
  ]);
  if (multiple) {
    galleryKeys(gallery, move);
    gallerySwipe(open, move);
  }
  show();
  return gallery;
}
