import {action, icon, node} from "./dom.js";
import {fetchPhoto, releasePhoto} from "./photo-loading.js";

function galleryKeys(element, move) {
  element.addEventListener("keydown", event => {
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
    event.preventDefault();
    move(event.key === "ArrowLeft" ? -1 : 1);
  });
}

function gallerySwipe(element, move) {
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

function galleryArrows({previousLabel, nextLabel, move, fallback}) {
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
      if (focused === previous && previous.hidden) (next.hidden ? fallback : next)?.focus({preventScroll: true});
      if (focused === next && next.hidden) (previous.hidden ? fallback : previous)?.focus({preventScroll: true});
    }
  };
}

export function photoCarousel({photos, label, openLabel, previousLabel, nextLabel, onOpen, loadPreview, cachedPreview}) {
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
    const selected = index;
    const src = photos[index].data;
    picture.hidden = false;
    if (loadPreview) {
      const cached = cachedPreview?.(src);
      if (cached) picture.src = cached;
      else picture.removeAttribute("src");
      loadPreview(src).then(result => {
        if (result && index === selected) picture.src = result;
      });
    } else picture.src = src;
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

export function photoViewer({photos, index, trigger, label, t, assets, details, pending = false, signal}) {
  const stage = trigger.closest(".booking-stage, [data-booking-stage]") || trigger.parentElement;
  if (!photos[index] || stage.querySelector(".store-viewer[open]")) return null;

  const close = action(icon("close"), () => dialog.close(), {
    class: "booking-button store-viewer-close", autofocus: true, "aria-label": t("Закрыть")
  });
  const arrows = galleryArrows({previousLabel: t("Назад"), nextLabel: t("Вперёд"), move, fallback: close});
  const preview = node("img", {class: "store-viewer-preview", alt: "", draggable: "false", decoding: "async"});
  const media = node("div", {class: "store-viewer-media"}, [preview]);
  const booking = node("div", {class: "store-viewer-details", "aria-live": "polite"});
  const frame = node("div", {class: "store-frame"}, [media, arrows.elements, booking]);
  const dialog = node("dialog", {class: "booking-dialog store-viewer", "aria-label": label}, [frame, close]);
  const clicked = trigger.querySelector("img[src]")?.currentSrc;
  const openedPhoto = photos[index];
  let frameRequest;
  let large;

  function clearDetail() {
    frameRequest?.abort();
    media.querySelector(".store-viewer-large")?.remove();
    releasePhoto(large);
    large = null;
  }

  function show() {
    const photo = photos[index];
    clearDetail();
    const request = frameRequest = new AbortController();
    function current() { return dialog.open && !request.signal.aborted; }

    dialog.dataset.photoIndex = index;
    arrows.update(index, photos.length);
    booking.replaceChildren(...(!pending && details ? details(photo, () => dialog.close()) : []));
    const available = assets.cached(photo.data) || assets.cached(photo.thumb) ||
      ((photo === openedPhoto || photo.id && photo.id === openedPhoto.id) && clicked);
    if (available) preview.src = available;
    else {
      preview.removeAttribute("src");
      assets.load(photo.data || photo.thumb).then(src => {
        if (src && current()) preview.src = src;
      });
    }

    if (!pending && photo.large && photo.large !== photo.data && photo.large !== photo.thumb) {
      fetchPhoto(photo.large, request.signal, "high").then(async src => {
        if (!src || !current()) return releasePhoto(src);
        const detail = node("img", {class: "store-viewer-large", src, alt: "", draggable: "false"});
        large = src;
        try {
          await detail.decode();
        } catch {
          releasePhoto(src);
          if (large === src) large = null;
          return;
        }
        if (current()) media.append(detail);
      });
    }
  }

  function move(delta) {
    const next = index + delta;
    if (next < 0 || next >= photos.length) return;
    index = next;
    show();
  }

  galleryKeys(dialog, move);
  gallerySwipe(media, move);
  dialog.addEventListener("click", event => {
    const target = event.target;
    if (target === dialog || target === frame || target === media || target === booking) dialog.close();
    else if (target instanceof HTMLImageElement && media.contains(target)) {
      if (!target.naturalWidth) return dialog.close();
      const {left, top, width, height} = target.getBoundingClientRect();
      const scale = Math.min(width / target.naturalWidth, height / target.naturalHeight);
      const x = Math.abs(event.clientX - left - width / 2);
      const y = Math.abs(event.clientY - top - height / 2);
      if (x > target.naturalWidth * scale / 2 || y > target.naturalHeight * scale / 2) dialog.close();
    }
  });
  const onAbort = () => dialog.close();
  signal?.addEventListener("abort", onAbort, {once: true});
  dialog.addEventListener("close", () => {
    signal?.removeEventListener("abort", onAbort);
    clearDetail();
    dialog.remove();
    trigger.focus({preventScroll: true});
  }, {once: true});
  stage.append(dialog);
  dialog.showModal();
  show();
  return {
    close: onAbort,
    active: () => dialog.open,
    keepPreview() {
      pending = false;
      details = null;
      if (dialog.open) show();
    },
    replacePhotos(rows) {
      if (!dialog.open) return true;
      const selected = rows.findIndex(row => row.id === photos[index].id);
      if (selected < 0) return false;
      photos = rows;
      index = selected;
      pending = false;
      show();
      return true;
    }
  };
}
