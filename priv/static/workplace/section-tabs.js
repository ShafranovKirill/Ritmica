// Draw the panel with a tab on top. Swapping the axes puts the same outline
// on the left. The stroke runs through pixel centres, including at the joins.
function drawOutline(svg, tab, vertical) {
  const box = svg.getBoundingClientRect();
  const rect = tab.getBoundingClientRect();
  const style = getComputedStyle(svg);
  const inset = parseFloat(style.strokeWidth) / 2;
  const radius = parseFloat(style.getPropertyValue("--radius"));
  const width = Math.round(vertical ? box.height : box.width) - inset;
  const height = Math.round(vertical ? box.width : box.height) - inset;
  const depth = Math.round(vertical ? rect.width : rect.height) + inset;
  const start = Math.max(inset, Math.round(vertical ? rect.top - box.top : rect.left - box.left) + inset);
  const end = Math.min(width, Math.round(vertical ? rect.bottom - box.top : rect.right - box.left) - inset);
  const path = svg.firstElementChild;
  const arc = (r, x, y, sweep = 1) => `A${r} ${r} 0 0 ${sweep} ${x} ${y}`;
  const r = Math.min(radius, (height - depth) / 2, (width - inset) / 2);
  if (r <= 0) return;

  // If a horizontal strip scrolls, only include the visible part of the tab.
  const lines = [`M${inset} ${height - r}`];
  if (end > start) {
    const left = Math.min(r, (start - inset) / 2);
    const right = Math.min(r, (width - end) / 2);
    const tip = Math.min(r, (end - start) / 2, depth / 2);
    if (left) lines.push(`V${depth + left}`, arc(left, inset + left, depth),
      `H${start - left}`, arc(left, start, depth - left, 0));
    lines.push(`V${inset + tip}`, arc(tip, start + tip, inset),
      `H${end - tip}`, arc(tip, end, inset + tip));
    if (right) lines.push(`V${depth - right}`, arc(right, end + right, depth, 0),
      `H${width - right}`, arc(right, width, depth + right));
  } else {
    lines.push(`V${depth + r}`, arc(r, inset + r, depth), `H${width - r}`, arc(r, width, depth + r));
  }
  lines.push(`V${height - r}`, arc(r, width - r, height),
    `H${inset + r}`, arc(r, inset, height - r), "Z");
  const d = lines.join(" ");
  if (path.getAttribute("d") !== d) path.setAttribute("d", d);
  if (vertical !== path.hasAttribute("transform")) {
    if (vertical) path.setAttribute("transform", "matrix(0 1 1 0 0 0)");
    else path.removeAttribute("transform");
  }
}

export const sectionTabs = {
  mounted() {
    this.list = this.el.querySelector(":scope > .section-tabs-rail > [role=tablist]");
    const svg = this.el.querySelector(":scope > .section-tabs-outline");
    this.draw = () => drawOutline(svg, this.active, this.list.getAttribute("aria-orientation") === "vertical");
    this.tabs = () => [...this.list.children];
    this.select = id => {
      const tabs = this.tabs();
      this.active = tabs.find(tab => tab.getAttribute("aria-controls") === id) || tabs[0];
      for (const tab of tabs) {
        const selected = tab === this.active;
        tab.setAttribute("aria-selected", String(selected));
        tab.tabIndex = selected ? 0 : -1;
        document.getElementById(tab.getAttribute("aria-controls")).hidden = !selected;
      }
      this.draw();
    };
    this.orientation = () => {
      const vertical = getComputedStyle(this.list).flexDirection === "column";
      this.list.setAttribute("aria-orientation", vertical ? "vertical" : "horizontal");
    };
    this.orientation();
    this.resize = new ResizeObserver(() => {
      this.orientation();
      this.draw();
    });
    this.resize.observe(this.el);
    this.resize.observe(this.list);
    this.tabs().forEach(tab => this.resize.observe(tab));
    // The sticky list can move relative to the panel without changing size.
    this.scroll = event => {
      if (event.target !== this.list && !event.target.contains(this.el)) return;
      if (!this.frame) this.frame = requestAnimationFrame(() => {
        this.frame = null;
        this.draw();
      });
    };
    document.addEventListener("scroll", this.scroll, true);
    this.list.addEventListener("click", event => {
      const tab = event.target.closest("[role=tab]");
      if (tab) this.select(tab.getAttribute("aria-controls"));
    });
    this.list.addEventListener("keydown", event => {
      const tabs = this.tabs();
      const index = tabs.indexOf(event.target);
      if (index < 0 || event.altKey || event.ctrlKey || event.metaKey) return;
      const vertical = this.list.getAttribute("aria-orientation") === "vertical";
      const next = {
        Home: 0, End: tabs.length - 1,
        [vertical ? "ArrowDown" : "ArrowRight"]: (index + 1) % tabs.length,
        [vertical ? "ArrowUp" : "ArrowLeft"]: (index + tabs.length - 1) % tabs.length
      }[event.key];
      if (next === undefined) return;
      event.preventDefault();
      this.select(tabs[next].getAttribute("aria-controls"));
      this.active.focus();
    });
    const panelFor = target => [...this.el.querySelectorAll(":scope > .section-tabs-content > [role=tabpanel]")]
      .find(panel => panel.contains(target));
    this.reveal = event => {
      const panel = panelFor(event.target);
      if (panel) this.select(panel.id);
    };
    this.el.addEventListener("ritmica:reveal-error", this.reveal);
    this.el.addEventListener("invalid", this.reveal, true);
    const target = document.getElementById(location.hash.slice(1));
    const panel = panelFor(target);
    this.select(panel?.id);
    if (panel) requestAnimationFrame(() => {
      if (!target.isConnected) return;
      target.scrollIntoView({block: "center"});
      (target.querySelector("[data-tab-focus]") || target).focus({preventScroll: true});
    });
  },
  updated() {
    this.orientation();
    this.select(this.active?.getAttribute("aria-controls"));
  },
  destroyed() {
    this.resize.disconnect();
    document.removeEventListener("scroll", this.scroll, true);
    cancelAnimationFrame(this.frame);
  }
};
