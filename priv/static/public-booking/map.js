// Call only on explicit request. A hidden or unconfirmed address never loads a frame.
export function showPoint(container, point, preview = false, t = label => label) {
  container.replaceChildren();
  if (!point || (!preview && point.confirmed !== true)) return false;
  const {lat, lon} = point;
  if (![lat, lon].every(Number.isFinite) || Math.abs(lat) > 85.051129 || Math.abs(lon) > 180) return false;
  const marker = [lat, lon].join(",");
  const bbox = [lon - .005, lat - .003, lon + .005, lat + .003].join(",");
  const frame = document.createElement("iframe");
  frame.title = t("Место приёма");
  frame.width = "100%";
  frame.height = "260";
  frame.referrerPolicy = "origin";
  frame.src = "https://www.openstreetmap.org/export/embed.html?" + new URLSearchParams({bbox, marker, layer:"mapnik"});
  const link = (text, href) => {
    const a = document.createElement("a");
    a.textContent = text;
    a.href = href;
    a.target = "_blank";
    a.rel = "noopener noreferrer";
    return a;
  };
  container.append(frame, link("© OpenStreetMap contributors", "https://www.openstreetmap.org/copyright"),
    " · ", link(t("Открыть карту"), "https://www.openstreetmap.org/?mlat=" + lat + "&mlon=" + lon + "#map=17/" + lat + "/" + lon));
  return true;
}
