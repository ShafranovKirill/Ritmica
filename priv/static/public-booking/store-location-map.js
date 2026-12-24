import {action, icon, node} from "./dom.js";

const bright = "https://tiles.openfreemap.org/styles/bright";
const quiet = {class: "booking-button booking-quiet"};

export function confirmedPoint(point) {
  return point?.confirmed === true && [point.lat, point.lon].every(Number.isFinite) &&
    Math.abs(point.lat) <= 85.051129 && Math.abs(point.lon) <= 180;
}

function geoPin() {
  const namespace = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(namespace, "svg");
  svg.setAttribute("viewBox", "0 0 32 42");
  for (const [fill, d] of [
    ["#fff", "M16 42C12 37 0 25 0 16a16 16 0 1 1 32 0c0 9-12 21-16 26Z"],
    ["currentColor", "M16 39C11.5 33.5 2 23.8 2 16a14 14 0 1 1 28 0c0 7.8-9.5 17.5-14 23Z"],
    ["#fff", "M16 22a6 6 0 1 1 0-12 6 6 0 0 1 0 12Z"]
  ]) {
    const path = document.createElementNS(namespace, "path");
    path.setAttribute("fill", fill);
    path.setAttribute("d", d);
    svg.append(path);
  }
  return node("span", {class: "store-geo-pin", "aria-hidden": "true"}, [svg]);
}

function creditLink(text, href) {
  return node("a", {href, target: "_blank", rel: "noopener noreferrer"}, [text]);
}

export function mapSnapshot(url, t, open) {
  const photo = node("img", {src: url, alt: "", draggable: "false",
    decoding: "async", loading: open ? "lazy" : "eager"});
  const content = [photo, geoPin()];
  const surface = open ? action(content, open, {
    class: "booking-button store-map-preview", "aria-label": t("Карта расположения"), "aria-haspopup": "dialog"
  }) : node("div", {class: "store-map-preview"}, content);
  const element = node("div", {class: "store-map-snapshot"}, [surface]);
  if (!open) {
    element.append(node("div", {class: "store-map-credits"}, [
      creditLink("© OpenMapTiles", "https://www.openmaptiles.org/"), " · ",
      creditLink("© OpenStreetMap", "https://www.openstreetmap.org/copyright")
    ]));
  }

  function mount(signal, onFailure) {
    const fail = () => {
      if (surface === document.activeElement) onFailure?.();
      element.hidden = true;
    };
    photo.addEventListener("error", fail, {signal, once: true});
    if (photo.complete && !photo.naturalWidth) fail();
  }
  return {element, mount};
}

// Keep the same, sized MapLibre container in the dialog while it is closed.
// It can render without becoming interactive or entering the tab order.
export function locationMap({point, address, snapshot, externalMap, t}) {
  const title = node("h2", {id: "store-map-title"}, [t("Место приёма")]);
  const addressText = node("p", {id: "store-map-address", class: "store-map-address"}, [address]);
  const close = action(icon("close"), () => dialog.close(), {
    ...quiet, autofocus: true, "aria-label": t("Закрыть")
  });
  const fallback = snapshot ? mapSnapshot(snapshot, t) : null;
  const fallbackMessage = node("p", {class: "store-map-fallback-message", role: "status"}, [t("Загружаем карту…")]);
  const canvas = node("div", {class: "store-map-canvas", inert: true, "aria-hidden": "true"});
  const zoomIn = action("+", () => map?.zoomIn(), {...quiet, "aria-label": t("Приблизить карту")});
  const zoomOut = action("−", () => map?.zoomOut(), {...quiet, "aria-label": t("Отдалить карту")});
  const zoom = node("div", {class: "store-map-zoom", hidden: true}, [zoomIn, zoomOut]);
  const area = node("div", {class: "store-map", "data-map-state": "loading"}, [
    fallback?.element, fallbackMessage, canvas, zoom
  ]);
  const dialog = node("dialog", {class: "booking-dialog store-map-dialog", "aria-labelledby": title.id,
    "aria-describedby": addressText.id}, [
    node("div", {class: "booking-dialog-heading"}, [
      node("div", {}, [title, addressText]), close
    ]),
    area,
    externalMap && node("div", {class: "store-map-footer"}, [externalMap])
  ]);
  let signal;
  let map;
  let marker;
  let trigger;
  let timeout;
  let timing;
  let started = false;

  function dispose() {
    clearTimeout(timeout);
    marker?.remove();
    if (map) {
      map.off("error", fail);
      map.getCanvas().removeEventListener("webglcontextlost", fail);
      map.remove();
    }
    marker = null;
    map = null;
    canvas.replaceChildren();
  }

  function fail() {
    if (canvas.contains(document.activeElement) || zoom.contains(document.activeElement)) {
      close.focus({preventScroll: true});
    }
    dispose();
    area.dataset.mapState = "failed";
    canvas.inert = true;
    canvas.setAttribute("aria-hidden", "true");
    zoom.hidden = true;
    if (fallback) {
      const photo = fallback.element.querySelector("img");
      fallback.element.hidden = photo.complete && !photo.naturalWidth;
    }
    fallbackMessage.textContent = t("Карта недоступна");
    fallbackMessage.hidden = false;
  }

  async function begin() {
    if (started || signal?.aborted || !dialog.isConnected) return;
    started = true;
    timing?.();
    try {
      const {Map, Marker} = await import("../vendor/maplibre-gl.mjs");
      if (signal.aborted || !dialog.isConnected) return;
      const center = [point.lon, point.lat];
      map = new Map({
        container: canvas,
        style: bright,
        center,
        zoom: 16,
        minZoom: 3,
        maxZoom: 19,
        dragRotate: false,
        pitchWithRotate: false,
        fadeDuration: 0,
        attributionControl: {compact: false},
        locale: {"Map.Title": t("Карта расположения")}
      });
      map.touchZoomRotate.disableRotation();
      marker = new Marker({element: geoPin(), anchor: "bottom"}).setLngLat(center).addTo(map);
      const setZoom = () => {
        zoomIn.disabled = map.getZoom() >= map.getMaxZoom();
        zoomOut.disabled = map.getZoom() <= map.getMinZoom();
      };
      timeout = setTimeout(fail, 8000);
      map.once("error", fail);
      map.once("load", () => {
        clearTimeout(timeout);
        map.off("error", fail);
        area.dataset.mapState = "ready";
        const hadFallbackFocus = fallback?.element.contains(document.activeElement);
        fallbackMessage.hidden = true;
        if (fallback) fallback.element.hidden = true;
        canvas.inert = false;
        canvas.removeAttribute("aria-hidden");
        zoom.hidden = false;
        if (hadFallbackFocus) close.focus({preventScroll: true});
        map.on("zoom", setZoom);
        setZoom();
      });
      map.getCanvas().addEventListener("webglcontextlost", fail, {once: true});
    } catch { fail(); }
  }

  function mount(section, ownerSignal) {
    signal = ownerSignal;
    section.append(dialog);
    fallback?.mount(signal);
    const schedule = () => {
      if (started || document.hidden || document.readyState !== "complete" || timing) return;
      const warm = () => {
        timing = null;
        if (!document.hidden) begin();
      };
      if (window.requestIdleCallback) {
        const id = requestIdleCallback(warm, {timeout: 2000});
        timing = () => cancelIdleCallback(id);
      } else {
        const id = setTimeout(warm, 0);
        timing = () => clearTimeout(id);
      }
    };
    window.addEventListener("load", schedule, {once: true, signal});
    document.addEventListener("visibilitychange", schedule, {signal});
    schedule();
    signal.addEventListener("abort", () => {
      timing?.();
      dispose();
      dialog.remove();
    }, {once: true});
  }

  function open(control) {
    trigger = control;
    dialog.showModal();
    map?.resize();
    begin();
  }

  dialog.addEventListener("close", () => {
    trigger?.focus({preventScroll: true});
  });
  return {mount, open};
}
