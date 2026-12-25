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

export function locationPhotos(branch, purpose) {
  const source = document.getElementById("booking-about-location-" + branch.id);
  return Array.from(source?.querySelectorAll('img[data-location-photo="' + purpose + '"][src]') || []);
}

export function locationGallery(branch, t, view) {
  const photos = locationPhotos(branch, "gallery").map(img => ({data: img.getAttribute("src")}));
  if (!photos.length) return null;

  const label = t("Фото локации");
  const picture = node("img", {alt: "", draggable: "false", decoding: "async", width: 360, height: 360});
  const open = action([picture, node("span", {class: "store-gallery-expand"}, [icon("expand")])],
    event => view(photos, index, event.currentTarget), {
      class: "booking-button store-gallery-open", "aria-haspopup": "dialog"
    });
  const status = node("span", {class: "store-gallery-status", role: "status"});
  const dots = photos.map(() => node("span"));
  let index = 0;
  function show() {
    const position = (index + 1) + " / " + photos.length;
    picture.hidden = false;
    picture.src = photos[index].data;
    open.setAttribute("aria-label", t("Открыть фото локации") + " " + position);
    dots.forEach((dot, i) => dot.classList.toggle("current", index === i));
  }
  function move(delta) {
    index = (index + delta + photos.length) % photos.length;
    show();
    status.textContent = label + " " + (index + 1) + " / " + photos.length;
  }
  const multiple = photos.length > 1;
  const arrow = (delta, symbol, title) => action(icon(symbol), () => move(delta), {
    class: "booking-button store-gallery-arrow",
    "aria-label": label + " · " + t(title)
  });
  const frame = node("div", {class: "store-gallery-frame"}, [
    open,
    multiple && [arrow(-1, "previous", "Назад"), arrow(1, "next", "Вперёд")]
  ]);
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
