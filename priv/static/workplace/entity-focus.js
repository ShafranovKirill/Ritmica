// Per-tab viewport bookmarks. Never store query text, hrefs or form values.
const storageKey = "ritmica:entity-focus";
function key(url) {
  const fields = ["branch", "day", "series", "record", "session", "client", "detail",
    "service_info", "branch_info", "schedule_page"];
  return url.pathname + fields.map(name => {
    const value = url.searchParams.get(name);
    return value && /^(?:[0-9-]+)$/.test(value) ? value : "";
  }).join("/");
}

function bookmarks() {
  try { return JSON.parse(sessionStorage.getItem(storageKey)) || []; }
  catch { return []; }
}

function positions(link) {
  const nodes = [];
  for (let node = link.parentElement; node; node = node.parentElement) {
    if (node.scrollHeight > node.clientHeight || node.scrollWidth > node.clientWidth) nodes.push(node);
  }
  return nodes;
}

export function installEntityFocus() {
  let current = key(new URL(location.href));
  document.addEventListener("click", event => {
    const link = event.target.closest("a[data-phx-link]");
    if (!link || event.ctrlKey || event.metaKey || event.shiftKey || !location.pathname.startsWith("/panel/companies/")) return;
    const next = key(new URL(link.href));
    // Section switches and return links are not entry points into a record.
    if (next === current || link.closest("#workplace-sidebar, .header-tabs, .work-visit-tabs") ||
        link.matches("[data-group-close],[data-close-visit],.schedule-drawer-back,.work-back-link")) return;
    const entry = {source: current, next, id: link.id, x: scrollX, y: scrollY,
      offsets: positions(link).map(node => [node.scrollLeft, node.scrollTop])};
    try {
      const rows = bookmarks().filter(row => row.source !== current);
      sessionStorage.setItem(storageKey, JSON.stringify([entry, ...rows.slice(0, 9)]));
    } catch { /* Storage disabled. The dialog hook still restores local focus. */ }
  }, true);

  window.addEventListener("phx:page-loading-stop", () => {
    const previous = current;
    current = key(new URL(location.href));
    if (current === previous) return;
    const row = bookmarks().find(item => item.source === current && item.next === previous);
    if (!row) return;
    requestAnimationFrame(() => requestAnimationFrame(() => {
      if (key(new URL(location.href)) !== row.source) return;
      const scope = document.querySelector("dialog:modal") || document.querySelector("main") || document;
      const links = Array.from(scope.querySelectorAll("a[data-phx-link]")).filter(a => a.getClientRects().length);
      const target = links.find(a => row.id && a.id === row.id) ||
        links.find(a => key(new URL(a.href)) === previous);
      if (target) {
        window.scrollTo(row.x, row.y);
        positions(target).forEach((node, i) => {
          if (row.offsets[i]) node.scrollTo(...row.offsets[i]);
        });
        target.focus({preventScroll: true});
        target.scrollIntoView({block: "nearest", inline: "nearest"});
      } else {
        const heading = scope.querySelector("h1,h2,h3") || document.querySelector("h1");
        if (heading) {
          heading.tabIndex = -1;
          heading.focus();
        }
      }
    }));
  });
}
