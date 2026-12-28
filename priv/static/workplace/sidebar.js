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
          button, a {font:inherit; color:inherit; border:0; border-radius:var(--calendar-day-radius); cursor:pointer}
          button {background:transparent; width:1.75rem; height:1.75rem; display:grid; place-items:center}
          svg {width:14px; height:14px; stroke:currentColor; fill:none; stroke-width:1.7}
          .grid {display:grid; grid-template-columns:repeat(7,minmax(0,1fr)); gap:2px; text-align:center}
          span {font-size:.67rem; color:var(--muted); line-height:1.75}
          a {display:grid; place-items:center; height:1.55rem; text-decoration:none; line-height:1}
          :host(#sidebar-journal-calendar) header {margin-bottom:2px}
          @media (min-width:761px) {
            :host(#sidebar-journal-calendar) a {height:1.45rem}
          }
          button:hover, a:hover {background:var(--hover)}
          a[aria-current], a.in-week {background:var(--primary); color:var(--on-primary); font-weight:700}
          a:is([aria-current], .in-week):focus-visible {outline-color:var(--on-primary)}
          :host([data-week-start]) .grid {column-gap:0}
          a.in-week {border-radius:0}
          a.in-week:nth-child(7n+1) {border-radius:var(--calendar-day-radius) 0 0 var(--calendar-day-radius)}
          a.in-week:nth-child(7n) {border-radius:0 var(--calendar-day-radius) var(--calendar-day-radius) 0}
          :focus-visible {outline:2px var(--ritmica-focus-outline-style, solid) var(--focus); outline-offset:-2px}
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

  attributeChangedCallback(name, previous, current) {
    if (!this.isConnected || !this.month || previous === current) return;
    if (name === "data-day") this.resetMonth();
    else this.renderMonth();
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
    const focusedDay = this.shadowRoot.activeElement?.dataset.day;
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
      link.dataset.day = iso;
      link.textContent = date.getUTCDate();
      link.setAttribute("aria-label", t("Открыть расписание") + " · " + date.toLocaleDateString(document.documentElement.lang, {dateStyle:"full", timeZone:"UTC"}));
      if (iso === this.selected.toISOString().slice(0,10)) link.setAttribute("aria-current", "date");
      if (weekStart && iso >= weekStart && iso <= weekEnd) link.classList.add("in-week");
      if (!weekStart && date.getUTCDate() === 1) link.style.gridColumnStart = (date.getUTCDay()+6)%7+1;
      days.append(link);
      date.setUTCDate(date.getUTCDate()+1);
    }
    if (focusedDay) {
      const link = days.querySelector(`[data-day="${focusedDay}"]`) || days.querySelector('[aria-current="date"]');
      link?.focus({preventScroll:true});
    }
  }
}

function clickedCalendarDay(event) {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
  return event.composedPath().find(node => node instanceof HTMLAnchorElement && node.dataset.day);
}

export const sidebarJournalCalendar = {
  mounted() {
    this.onClick = event => {
      const link = clickedCalendarDay(event);
      if (!link || !this.liveSocket.isConnected()) return;

      event.preventDefault();
      const shell = this.el.closest(".work-shell");
      if (shell?.classList.contains("sidebar-expanded")) toggleRail(shell, false);

      if (this.el.dataset.navigation === "patch") this.js().patch(link.href);
      else this.js().navigate(link.href);
    };
    this.el.addEventListener("click", this.onClick);
  },
  destroyed() {
    this.el.removeEventListener("click", this.onClick);
  }
};

export const journalDateCalendar = {
  mounted() {
    const calendar = this.el.querySelector("ritmica-calendar");
    this.el.addEventListener("toggle", event => {
      if (event.newState === "open") {
        calendar.resetMonth();
        calendar.shadowRoot.querySelector('[aria-current="date"]')?.focus({preventScroll:true});
      }
    });
    this.el.addEventListener("click", event => {
      const link = clickedCalendarDay(event);
      if (!link || !this.liveSocket.isConnected()) return;
      event.preventDefault();
      this.el.hidePopover();
      document.getElementById("journal-date-trigger")?.focus({preventScroll:true});
      this.js().patch(link.href);
    });
  }
};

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

export function restoreWorkspaceMenuFocus(trigger, menu) {
  const shell = menu.closest(".work-shell");
  if (window.matchMedia("(max-width:760px)").matches) toggleRail(shell, true);

  if (menu.matches(":popover-open")) {
    trigger.focus({preventScroll:true});
    return;
  }

  menu.addEventListener("toggle", () => trigger.focus({preventScroll:true}), {once:true});
  menu.showPopover();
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
      if (event.target.closest("#branch-panel-all-sections")) this.showAllSections = true;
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

    const navigation = this.el.querySelector(".branch-quick-panel");
    const activeGroup = navigation?.querySelector(".work-nav-group.is-active");
    const currentPanel = this.el.dataset.panelCurrent;
    if (navigation && (this.quickNavigation !== navigation ||
        this.activeGroup !== activeGroup || this.currentPanel !== currentPanel)) {
      for (const details of navigation.querySelectorAll(".work-nav-disclosure details")) {
        details.open = details.closest(".work-nav-group") === activeGroup;
      }
    }
    this.quickNavigation = navigation;
    this.activeGroup = activeGroup;
    this.currentPanel = currentPanel;
    if (this.showAllSections) {
      this.showAllSections = false;
      const standard = this.el.querySelector(".work-sidebar-nav");
      if (standard) {
        const group = standard.querySelector(".work-nav-group.is-active") || standard;
        const trigger = group.querySelector("summary, a[href]");
        trigger?.focus({preventScroll:true});
        trigger?.scrollIntoView({block:"nearest"});
      }
    }

    const {workspaceActor: actor, workspaceOrg: org, workspaceBranch: branch} = this.el.dataset;
    if (!actor || !org) return;

    const key = orgId => `ritmica:workspace:${actor}:${orgId}`;
    if (branch) {
      sessionStorage.setItem(key(org), branch);
      const dateKey = key(org) + ":" + branch + ":day";
      if (this.el.dataset.journalDay) sessionStorage.setItem(dateKey, this.el.dataset.journalDay);
      const day = sessionStorage.getItem(dateKey);
      if (day && !this.el.dataset.journalDay && /^\d{4}-\d{2}-\d{2}$/.test(day)) {
        const journal = "/panel/companies/" + org + "/locations/" + branch + "/journal";
        for (const link of this.el.querySelectorAll("a[href]")) {
          if (link.pathname === journal && !link.search) link.search = "?day=" + day;
        }
        const calendar = this.el.querySelector("#sidebar-journal-calendar");
        if (calendar?.dataset.journal === journal && calendar.dataset.navigation === "navigate") calendar.dataset.day = day;
      }
    }

    for (const link of this.el.querySelectorAll("[data-workspace-branch-paths]")) {
      const last = sessionStorage.getItem(key(link.dataset.workspaceOrganization));
      const paths = JSON.parse(link.dataset.workspaceBranchPaths);
      link.href = Object.hasOwn(paths, last) ? paths[last] : link.dataset.workspaceDefaultPath;
    }
  },

  destroyed() {
    this.el.removeEventListener("toggle", this.onToggle, true);
    this.el.removeEventListener("click", this.onClick);
  }
};

function installSidebar() {
  document.addEventListener("submit", event => {
    if (event.target.matches("[data-language-form]")) {
      event.target.elements.return_to.value = location.pathname + location.search + location.hash;
    }
  });
  const groupSelector = ".work-nav-disclosure details";
  const directLink = ".work-nav-group > a.work-nav-item";
  const flyoutTrigger = groupSelector + " > summary, " + directLink;
  let flyout;
  let leaveTimer;

  function closeFlyout() {
    clearTimeout(leaveTimer);
    if (!flyout) return;
    const {menu, details, wasOpen} = flyout;
    flyout = null;
    if (menu.matches(":popover-open")) menu.hidePopover();
    menu.removeAttribute("popover");
    menu.style.removeProperty("left");
    menu.style.removeProperty("top");
    if (details) details.open = wasOpen;
  }

  function showFlyout(trigger) {
    if (!trigger?.closest(".journal-rail-compact") || !matchMedia("(min-width:761px)").matches) return false;
    clearTimeout(leaveTimer);
    if (flyout?.trigger === trigger) return true;
    closeFlyout();
    const details = trigger.closest("details");
    const menu = details ? details.closest(".work-nav-disclosure").querySelector(".work-nav-children") : trigger.querySelector(".work-nav-label");
    flyout = {details, menu, trigger, group: trigger.closest(".work-nav-group"), wasOpen: details?.open};
    if (details) details.open = true;
    menu.popover = "manual";
    menu.showPopover();
    const bounds = trigger.getBoundingClientRect();
    menu.style.left = trigger.closest(".work-sidebar").getBoundingClientRect().right + 6 + "px";
    const top = details ? bounds.top : bounds.top + (bounds.height - menu.offsetHeight) / 2;
    menu.style.top = Math.max(4, Math.min(top, innerHeight - menu.offsetHeight - 4)) + "px";
    return true;
  }

  document.addEventListener("pointerover", event => {
    if (event.pointerType === "touch") return;
    if (flyout?.group.contains(event.target)) clearTimeout(leaveTimer);
    const trigger = event.target.closest(flyoutTrigger);
    if (trigger) showFlyout(trigger);
  });
  document.addEventListener("pointerout", event => {
    if (!flyout?.group.contains(event.target) || flyout.group.contains(event.relatedTarget)) return;
    leaveTimer = setTimeout(() => {
      if (!flyout?.menu.contains(document.activeElement) && !flyout?.menu.querySelector(":popover-open")) closeFlyout();
    }, 160);
  });
  document.addEventListener("focusin", event => {
    if (flyout && !flyout.group.contains(event.target)) closeFlyout();
    if (event.target.matches(directLink + ":focus-visible")) showFlyout(event.target);
  });
  document.addEventListener("pointerdown", event => {
    if (flyout && !flyout.group.contains(event.target)) closeFlyout();
  });
  document.addEventListener("scroll", event => {
    if (flyout && !flyout.menu.contains(event.target)) closeFlyout();
  }, true);
  window.addEventListener("resize", closeFlyout);
  window.addEventListener("phx:page-loading-start", closeFlyout);
  function closePreview(except) {
    for (const details of document.querySelectorAll(".work-sidebar-nav .work-nav-group:not(.is-active) .work-nav-disclosure details[open]")) {
      if (details !== except) details.open = false;
    }
  }
  window.addEventListener("phx:navigate", () => closePreview());
  window.addEventListener("phx:page-loading-stop", () => {
    const shell = document.querySelector(".work-shell");
    if (shell) syncJournalRail(shell);
  });
  customElements.define("ritmica-calendar", SidebarCalendar);
  customElements.define("ritmica-rail-toggle", class extends HTMLElement {
    connectedCallback() {
      const shell = this.closest(".work-shell");
      try {
        shell.classList.toggle("journal-rail-compact", sessionStorage.getItem("work-rail-compact") === "true");
      } catch { /* Storage is optional. */ }
      // An async module can define this element before its button is parsed.
      if (this.querySelector("[data-journal-rail]")) syncJournalRail(shell);
      else {
        const observer = new MutationObserver(() => {
          if (this.querySelector("[data-journal-rail]")) {
            observer.disconnect();
            syncJournalRail(shell);
          }
        });
        observer.observe(this, {childList: true, subtree: true});
      }
    }
  });
  document.addEventListener("click", event => {
    const button = event.target.closest("[data-sidebar-toggle]");
    const shell = event.target.closest(".work-shell");
    const summary = event.target.closest(".work-nav-disclosure details > summary");
    if (summary && showFlyout(summary)) {
      event.preventDefault();
      if (event.detail === 0) flyout.menu.querySelector("a[href],button")?.focus();
      return;
    }
    if (summary?.closest(".branch-quick-panel")) {
      if (!summary.parentElement.open) {
        for (const details of summary.closest(".branch-quick-panel").querySelectorAll(groupSelector + "[open]")) {
          if (details !== summary.parentElement) details.open = false;
        }
      }
    } else if (summary) closePreview(summary.parentElement);
    else if (button || !event.target.closest(".work-sidebar")) closePreview();
    if (shell && event.target.closest("[data-journal-rail]")) {
      if (window.matchMedia("(max-width:760px)").matches) {
        toggleRail(shell, !shell.classList.contains("sidebar-expanded"));
      } else {
        const compact = shell.classList.toggle("journal-rail-compact");
        try {
          sessionStorage.setItem("work-rail-compact", String(compact));
        } catch { /* Storage is optional. */ }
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
    if (event.key === "Escape" && flyout) {
      if (flyout.menu.querySelector(":popover-open")) return;
      const {trigger} = flyout;
      closeFlyout();
      trigger.focus({preventScroll:true});
      event.preventDefault();
      return;
    }
    if (event.key === "Escape") {
      const details = event.target.closest(".work-nav-disclosure")?.querySelector("details[open]");
      if (details) {
        details.open = false;
        details.querySelector("summary")?.focus({preventScroll:true});
        event.preventDefault();
        return;
      }
      closePreview();
    }
    if (event.key === "Escape" && shell) {
      toggleRail(shell, false);
    }
  });

  document.addEventListener("click", event => {
    for (const menu of document.querySelectorAll(".journal-topline details.journal-pop[open]")) {
      if (!menu.contains(event.target)) menu.open = false;
      else if (event.target.closest("a[href]")) {
        menu.open = false;
        if (menu.matches(".journal-settings")) menu.querySelector("summary").focus({preventScroll: true});
      }
    }
  });
  document.addEventListener("submit", event => {
    const menu = event.target.closest(".journal-topline details.journal-pop");
    if (menu) menu.open = false;
  });
  document.addEventListener("keydown", event => {
    if (event.key !== "Escape") return;
    const menu = document.querySelector(".journal-topline details.journal-pop[open]");
    const statuses = menu?.querySelector("#journal-status-options details[open]");
    if (statuses) {
      statuses.open = false;
      statuses.querySelector("summary").focus();
      return;
    }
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

// The desktop rail and mobile navigation work even if the LiveView bundle is still loading.
installSidebar();
document.documentElement.classList.add("work-sidebar-ready");
document.documentElement.classList.remove("work-sidebar-failed");
window.dispatchEvent(new Event("ritmica:sidebar-ready"));
