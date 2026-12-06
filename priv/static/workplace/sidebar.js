import {t} from "./translations.js";
class SidebarCalendar extends HTMLElement {
  static observedAttributes = ["data-day", "data-journal", "data-week-start"];

  connectedCallback() {
    if (!this.shadowRoot) {
      this.attachShadow({mode: "open"}).innerHTML = `
        <style>
          :host {display:block; font-size:.78rem; font-variant-numeric:tabular-nums}
          header {display:flex; align-items:center; justify-content:space-between; margin-bottom:.35rem}
          strong {font-weight:620; text-transform:capitalize}
          button, a {font:inherit; color:inherit; border:0; border-radius:.4rem; cursor:pointer}
          button {background:transparent; width:1.75rem; height:1.75rem; display:grid; place-items:center}
          svg {width:14px; height:14px; stroke:currentColor; fill:none; stroke-width:1.7}
          .grid {display:grid; grid-template-columns:repeat(7,minmax(0,1fr)); gap:2px; text-align:center}
          span {font-size:.67rem; color:var(--muted); line-height:1.75}
          a {display:grid; place-items:center; height:1.55rem; text-decoration:none; line-height:1}
          button:hover, a:hover {background:var(--hover)}
          a[aria-current], a.in-week {background:var(--brand); color:var(--on-primary); font-weight:700}
          :host([data-week-start]) .grid {column-gap:0}
          a.in-week {border-radius:0}
          a.in-week:nth-child(7n+1) {border-radius:.4rem 0 0 .4rem}
          a.in-week:nth-child(7n) {border-radius:0 .4rem .4rem 0}
          :focus-visible {outline:2px solid var(--focus); outline-offset:-2px}
        </style>
        <header><button type="button" aria-label="${t("Предыдущий месяц")}"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="m10 3-5 5 5 5"/></svg></button>
        <strong aria-live="polite"></strong><button type="button" aria-label="${t("Следующий месяц")}"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="m6 3 5 5-5 5"/></svg></button></header>
        <div class="grid weekdays"></div><div class="grid days"></div>`;
      this.shadowRoot.querySelector(".weekdays").innerHTML =
        [t("пн"),t("вт"),t("ср"),t("чт"),t("пт"),t("сб"),t("вс")].map(day => `<span>${day}</span>`).join("");
      this.shadowRoot.querySelectorAll("button").forEach((button, index) => {
        button.onclick = () => {
          this.month.setUTCMonth(this.month.getUTCMonth() + (index ? 1 : -1));
          this.renderMonth();
        };
      });
    }
    this.resetMonth();
  }

  attributeChangedCallback() {
    if (this.shadowRoot) this.resetMonth();
  }

  resetMonth() {
    const day = new Date(this.dataset.day + "T12:00:00Z");
    this.selected = Number.isFinite(day.getTime()) ? day : new Date();
    this.month = new Date(Date.UTC(this.selected.getUTCFullYear(), this.selected.getUTCMonth(), 1));
    this.renderMonth();
  }

  renderMonth() {
    const formatter = new Intl.DateTimeFormat(document.documentElement.lang, {month:"long", year:"numeric", timeZone:"UTC"});
    this.shadowRoot.querySelector("strong").textContent = formatter.format(this.month).replace(/ г\.$/, "");
    const days = this.shadowRoot.querySelector(".days");
    days.replaceChildren();
    const date = new Date(this.month);
    const end = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 1));
    const weekStart = this.dataset.weekStart;
    let weekEnd;
    if (weekStart) {
      const sunday = new Date(weekStart + "T00:00:00Z");
      sunday.setUTCDate(sunday.getUTCDate() + 6);
      weekEnd = sunday.toISOString().slice(0, 10);
      // Complete the first and last rows so a week can span two months.
      date.setUTCDate(date.getUTCDate() - (date.getUTCDay() + 6) % 7);
      end.setUTCDate(end.getUTCDate() + (8 - end.getUTCDay()) % 7);
    }
    while (date < end) {
      const iso = date.toISOString().slice(0,10);
      const link = document.createElement("a");
      const url = new URL(this.dataset.journal, location.origin);
      url.searchParams.set("day", iso);
      if (weekStart) url.searchParams.set("view", "week");
      link.href = url.href;
      link.textContent = date.getUTCDate();
      link.setAttribute("aria-label", date.toLocaleDateString(document.documentElement.lang, {dateStyle:"full", timeZone:"UTC"}));
      if (iso === this.selected.toISOString().slice(0,10)) link.setAttribute("aria-current", "date");
      if (weekStart && iso >= weekStart && iso <= weekEnd) link.classList.add("in-week");
      if (!weekStart && date.getUTCDate() === 1) link.style.gridColumnStart = (date.getUTCDay()+6)%7+1;
      days.append(link);
      date.setUTCDate(date.getUTCDate()+1);
    }
  }
}

export function syncJournalRail(shell) {
  const button = shell?.querySelector("[data-journal-rail]");
  if (!button) return;
  const mobile = window.matchMedia("(max-width:760px)").matches;
  const expanded = mobile ? shell.classList.contains("sidebar-expanded") : !shell.classList.contains("journal-rail-compact");
  button.setAttribute("aria-expanded", String(expanded));
}

function toggleRail(shell, expanded) {
  shell.classList.toggle("sidebar-expanded", expanded);
  const workspace = shell.querySelector(".work-workspace");
  if (workspace) workspace.inert = expanded;
  shell.querySelector("[data-sidebar-toggle]")?.setAttribute("aria-expanded", String(expanded));
  syncJournalRail(shell);
  const focusTarget = expanded ? "[data-sidebar-toggle]" : "[data-journal-rail]";
  shell.querySelector(focusTarget)?.focus({preventScroll:true});
}

export const workspaceSwitcher = {
  mounted() {
    this.showPanel = (menu, name) => {
      const target = menu.querySelector(`[data-workspace-panel="${name}"]`);
      if (!target) return;
      this.panel = name;
      for (const panel of menu.querySelectorAll("[data-workspace-panel]")) {
        panel.hidden = panel !== target;
      }
    };
    this.onClick = event => {
      const button = event.target.closest("[data-workspace-show]");
      if (!button) return;
      const menu = button.closest("#work-branch-menu");
      const name = button.dataset.workspaceShow;
      this.showPanel(menu, name);
      const next = name === "organizations"
        ? menu.querySelector("[data-workspace-organization]")
        : menu.querySelector("[data-workspace-show='organizations']");
      next?.focus();
    };
    this.onToggle = event => {
      if (event.target.id !== "work-branch-menu") return;
      const open = event.newState === "open";
      const trigger = this.el.querySelector("[popovertarget='work-branch-menu']");
      trigger?.setAttribute("aria-expanded", String(open));
      if (open) {
        this.showPanel(event.target, "branches");
        const panel = event.target.querySelector("[data-workspace-panel='branches']");
        (panel.querySelector("[aria-current]") || panel.querySelector("nav a, button"))?.focus();
      }
    };
    this.el.addEventListener("toggle", this.onToggle, true);
    this.el.addEventListener("click", this.onClick);
    this.updated();
  },

  updated() {
    const menu = this.el.querySelector("#work-branch-menu");
    const trigger = this.el.querySelector("[popovertarget='work-branch-menu']");
    if (trigger) trigger.setAttribute("aria-expanded", String(menu.matches(":popover-open")));
    if (menu) this.showPanel(menu, menu.querySelector("[data-workspace-panel='organizations']") &&
      this.panel === "organizations" ? "organizations" : "branches");

    const {workspaceActor: actor, workspaceOrg: org, workspaceBranch: branch} = this.el.dataset;
    if (!actor || !org) return;

    const key = orgId => `ritmica:workspace:${actor}:${orgId}`;
    if (branch) sessionStorage.setItem(key(org), branch);

    const options = [...this.el.querySelectorAll("[data-workspace-option]")];
    const remembered = orgId => {
      const id = sessionStorage.getItem(key(orgId));
      return orgId === org ? options.find(link => link.dataset.workspaceOption === id) : null;
    };

    for (const link of this.el.querySelectorAll("[data-workspace-network]")) {
      const url = new URL(link.dataset.networkPath, location.origin);
      const last = sessionStorage.getItem(key(link.dataset.workspaceNetwork));
      if (last && link.dataset.branchIds.split(" ").includes(last)) url.searchParams.set("branch", last);
      link.href = url.pathname + url.search;
    }

    const returnLink = this.el.closest(".work-shell").querySelector("[data-workspace-return]");
    if (returnLink) {
      const last = remembered(returnLink.dataset.workspaceReturn);
      returnLink.href = last ? last.getAttribute("href") : returnLink.dataset.pickerPath;
      returnLink.textContent = last
        ? returnLink.dataset.returnLabel.replace("{branch}", () => last.dataset.name)
        : returnLink.dataset.pickerLabel;
    }
  },

  destroyed() {
    this.el.removeEventListener("toggle", this.onToggle, true);
    this.el.removeEventListener("click", this.onClick);
  }
};

export function installSidebar() {
  document.addEventListener("submit", event => {
    if (event.target.matches("[data-language-form]")) {
      event.target.elements.return_to.value = location.pathname + location.search + location.hash;
    }
  });
  function closePreview(except) {
    for (const details of document.querySelectorAll(".work-nav-group:not(.is-active) > details[open]")) {
      if (details !== except) details.open = false;
    }
  }
  window.addEventListener("phx:navigate", () => closePreview());
  window.addEventListener("phx:page-loading-stop", () => {
    const shell = document.querySelector(".work-shell");
    if (shell && sessionStorage.getItem("work-rail-compact") === "true") {
      shell.classList.add("journal-rail-compact");
      syncJournalRail(shell);
    }
  });
  customElements.define("ritmica-calendar", SidebarCalendar);
  customElements.define("ritmica-rail-toggle", class extends HTMLElement {
    connectedCallback() {
      const shell = this.closest(".work-shell");
      shell.classList.toggle("journal-rail-compact", sessionStorage.getItem("work-rail-compact") === "true");
      syncJournalRail(shell);
    }
  });
  document.addEventListener("click", event => {
    const button = event.target.closest("[data-sidebar-toggle]");
    const shell = event.target.closest(".work-shell");
    const summary = event.target.closest(".work-nav-group > details > summary");
    if (summary) closePreview(summary.parentElement);
    else if (button || !event.target.closest(".work-sidebar")) closePreview();
    if (summary && shell?.classList.contains("journal-rail-compact") && matchMedia("(min-width:761px)").matches) {
      event.preventDefault();
      shell.classList.remove("journal-rail-compact");
      summary.parentElement.open = true;
      syncJournalRail(shell);
      return;
    }
    if (shell && event.target.closest("[data-journal-rail]")) {
      if (window.matchMedia("(max-width:760px)").matches) {
        toggleRail(shell, !shell.classList.contains("sidebar-expanded"));
      } else {
        sessionStorage.setItem("work-rail-compact", String(shell.classList.toggle("journal-rail-compact")));
        syncJournalRail(shell);
      }
      return;
    }
    if (event.defaultPrevented && !event.target.closest(".work-sidebar a[href]")) return;
    const switcher = event.target.closest("#work-branch-menu");
    if (switcher && event.target.closest("a[href]") &&
        !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) switcher.hidePopover();
    if (button && shell) toggleRail(shell, !shell.classList.contains("sidebar-expanded"));
    else if (shell?.classList.contains("sidebar-expanded") &&
        (!event.target.closest(".work-sidebar") ||
          (event.composedPath().some(node => node instanceof HTMLAnchorElement && node.hasAttribute("href")) &&
            !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey))) {
      toggleRail(shell, false);
    }
  });
  document.addEventListener("keydown", event => {
    const shell = document.querySelector(".work-shell.sidebar-expanded");
    const switcher = document.querySelector("#work-branch-menu:popover-open");
    if (switcher && event.key === "Escape") {
      event.preventDefault();
      switcher.hidePopover();
      document.querySelector("[popovertarget='work-branch-menu']")?.focus({preventScroll:true});
      return;
    }
    if (switcher?.contains(event.target) && ["ArrowUp", "ArrowDown", "Home", "End"].includes(event.key)) {
      const links = [...switcher.querySelectorAll("[data-workspace-panel]:not([hidden]) a[href], [data-workspace-panel]:not([hidden]) button")];
      if (!links.length) return;
      const index = links.indexOf(document.activeElement);
      const next = {Home: 0, End: links.length - 1, ArrowUp: index - 1, ArrowDown: index + 1}[event.key];
      event.preventDefault();
      links[(next + links.length) % links.length]?.focus();
      return;
    }
    if (event.key === "Escape" && document.querySelector("#work-account-menu:popover-open")) return;
    if (event.key === "Escape") closePreview();
    if (event.key === "Escape" && shell) {
      toggleRail(shell, false);
    }
  });

  document.addEventListener("click", event => {
    for (const menu of document.querySelectorAll(".journal-topline details.journal-pop[open]")) {
      if (!menu.contains(event.target) || event.target.closest("a[href]")) menu.open = false;
    }
  });
  document.addEventListener("submit", event => {
    const menu = event.target.closest(".journal-topline details.journal-pop");
    if (menu) menu.open = false;
  });
  document.addEventListener("keydown", event => {
    if (event.key !== "Escape") return;
    const menu = document.querySelector(".journal-topline details.journal-pop[open]");
    if (menu) {
      menu.open = false;
      menu.querySelector("summary").focus();
    }
  });
  window.matchMedia("(max-width:760px)").addEventListener("change", () => {
    const shell = document.querySelector(".work-shell");
    if (shell?.classList.contains("sidebar-expanded")) toggleRail(shell, false);
    else syncJournalRail(shell);
  });
}
