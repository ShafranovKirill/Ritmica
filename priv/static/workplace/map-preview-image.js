import {Map} from "../vendor/maplibre-gl.mjs";

const webpPrefix = "data:image/webp;base64,";
const maxBytes = 100 * 1024;

function encodePreview(canvas, qualities) {
  for (const quality of qualities) {
    const url = canvas.toDataURL("image/webp", quality);
    if (!url.startsWith(webpPrefix)) return null;
    const padding = url.endsWith("==") ? 2 : url.endsWith("=") ? 1 : 0;
    const bytes = (url.length - webpPrefix.length) * 3 / 4 - padding;
    if (bytes <= maxBytes) return url;
  }
  return null;
}

function capturePreview(canvas) {
  if (canvas.width === 1280 && canvas.height === 720) {
    const large = encodePreview(canvas, [0.84, 0.70, 0.56]);
    if (large) return large;
  }
  const small = document.createElement("canvas");
  small.width = 640;
  small.height = 360;
  const context = small.getContext("2d");
  if (!context) return null;
  context.drawImage(canvas, 0, 0, small.width, small.height);
  return encodePreview(small, [0.84, 0.68]);
}

export async function renderMapPreview({lat, lon}) {
  const container = document.createElement("div");
  container.style.cssText = "position:fixed;left:-10000px;top:0;width:640px;height:360px;pointer-events:none";
  container.setAttribute("aria-hidden", "true");
  document.body.append(container);

  let map;
  let timeout;
  try {
    map = new Map({
      container,
      style: "https://tiles.openfreemap.org/styles/bright",
      center: [lon, lat],
      zoom: 16,
      interactive: false,
      attributionControl: false,
      fadeDuration: 0,
      pixelRatio: 2,
      canvasContextAttributes: {preserveDrawingBuffer: true}
    });

    return await new Promise(resolve => {
      timeout = setTimeout(() => resolve(null), 8000);
      map.once("error", () => resolve(null));
      map.once("idle", () => {
        try {
          resolve(capturePreview(map.getCanvas()));
        } catch {
          resolve(null);
        }
      });
    });
  } finally {
    clearTimeout(timeout);
    map?.remove();
    container.remove();
  }
}
