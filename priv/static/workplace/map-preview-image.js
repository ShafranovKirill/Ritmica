import {Map} from "../vendor/maplibre-gl.mjs";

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
      pixelRatio: 1,
      canvasContextAttributes: {preserveDrawingBuffer: true}
    });

    return await new Promise(resolve => {
      timeout = setTimeout(() => resolve(null), 8000);
      map.once("error", () => resolve(null));
      map.once("idle", () => {
        try {
          const image = map.getCanvas().toDataURL("image/webp", 0.84);
          resolve(image.startsWith("data:image/webp;base64,") && image.length <= 136_559 ? image : null);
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
