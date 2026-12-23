// Run before first paint. The fallback stays available if this script cannot load.
(() => {
  const selector = ".work-client-region:not(.work-client-ready,.work-client-failed)";
  const root = document.documentElement;
  root.classList.add("work-client-loading", "work-sidebar-loading", "work-shell-loading", "work-page-loading");

  try {
    root.classList.toggle("work-startup-compact", sessionStorage.getItem("work-rail-compact") === "true");
  } catch { /* Storage is optional. */ }

  let resolveStartup;
  let shellStylesReady = false;
  let pageStylesReady = false;
  let sidebarFinished = false;
  let shellRevealed = false;
  const sidebarTimer = setTimeout(finishSidebarLoading, 8000);
  window.ritmicaWorkplaceReady = new Promise(resolve => { resolveStartup = resolve; });

  function revealPage() {
    if (!pageStylesReady || !shellRevealed) return;
    root.classList.remove("work-page-loading");
    document.querySelector(".work-workspace")?.removeAttribute("aria-busy");
    performance.mark("ritmica-workplace-ready");
    resolveStartup();
  }

  function revealShell() {
    if (!shellStylesReady || !sidebarFinished || shellRevealed) return;
    shellRevealed = true;
    root.classList.remove("work-shell-loading", "work-startup-compact");
    if (!pageStylesReady) document.querySelector(".work-workspace")?.setAttribute("aria-busy", "true");
    performance.mark("ritmica-workplace-shell-ready");
    revealPage();
  }

  // Fetch the shell styles immediately, independently of the page's full CSS
  // cascade. Non-matching media lets the inline first frame paint in parallel.
  const expectedShellStyles = Number(document.querySelector('meta[name="workplace-shell-styles"]').content);
  const criticalPageStyles = new Set(["/work-assets/workplace.css"]);
  if (!location.pathname.match(/^\/admin(?:\/|$)/)) {
    for (const style of ["staff_profile.css", "work_schedule.css", "public-booking.css", "vendor/event-calendar/event-calendar.min.css"]) {
      criticalPageStyles.add("/work-assets/" + style);
    }
  }
  const shellPending = {settled: new Set(), loaded: new Set()};
  const pagePending = {settled: new Set(), loaded: new Set()};
  const settledCriticalPageStyles = new Set();
  const styleTimer = setTimeout(() => {
    finishShellStyles();
    finishPageStyles();
  }, 45_000);

  function finishShellStyles() {
    if (shellStylesReady) return;
    shellStylesReady = true;
    if (!pageStylesReady || !mainStylesLoaded()) {
      for (const link of shellPending.loaded) link.media = "all";
    }
    if (pageStylesReady) clearTimeout(styleTimer);
    revealShell();
  }

  function mainStylesLoaded() {
    return [...pagePending.loaded].some(link => link.getAttribute("href") === "/work-assets/workplace.css");
  }

  function applyPageStyles() {
    for (const link of pagePending.loaded) link.media = "all";
    if (mainStylesLoaded()) {
      // The main CSS imports these same files in their canonical cascade.
      for (const link of shellPending.loaded) link.media = "print";
      root.classList.remove("work-styles-degraded");
    } else {
      for (const link of shellPending.loaded) link.media = "all";
      root.classList.add("work-styles-degraded");
    }
  }

  function finishPageStyles() {
    if (pageStylesReady) return;
    pageStylesReady = true;
    if (shellStylesReady) clearTimeout(styleTimer);
    applyPageStyles();
    performance.mark("ritmica-workplace-styles-ready");
    // A fully loaded main stylesheet also covers the early subset.
    if (mainStylesLoaded() || shellPending.settled.size === expectedShellStyles) finishShellStyles();
    revealPage();
  }

  function settleStyle(target, loaded) {
    if (!(target instanceof HTMLLinkElement)) return;
    if (target.hasAttribute("data-workplace-shell-style")) {
      shellPending.settled.add(target);
      if (loaded) shellPending.loaded.add(target);
      if (shellStylesReady && loaded && (!pageStylesReady || !mainStylesLoaded())) target.media = "all";
      if (shellPending.settled.size === expectedShellStyles) finishShellStyles();
    } else if (target.hasAttribute("data-workplace-style")) {
      pagePending.settled.add(target);
      if (loaded) pagePending.loaded.add(target);
      if (criticalPageStyles.has(target.getAttribute("href"))) settledCriticalPageStyles.add(target);
      if (pageStylesReady) applyPageStyles();
      if (settledCriticalPageStyles.size === criticalPageStyles.size) finishPageStyles();
    }
  }

  window.ritmicaStyleSettled = settleStyle;

  class LoadingWatch extends HTMLElement {
    connectedCallback() {
      const region = this.closest(selector);
      if (!region) return;
      this.region = region;
      region.setAttribute("aria-busy", "true");
      this.observer = new MutationObserver(() => {
        if (!region.matches(selector)) this.stop();
      });
      this.observer.observe(region, {attributes: true, attributeFilter: ["class"]});
      window.ritmicaWorkplaceReady.then(() => {
        if (!region.isConnected || !region.matches(selector)) return;
        this.timer = setTimeout(() => {
          if (region.isConnected && region.matches(selector)) region.classList.add("work-client-failed");
          this.stop();
        }, 8000);
      });
    }

    disconnectedCallback() { this.stop(); }

    stop() {
      clearTimeout(this.timer);
      this.observer?.disconnect();
      this.region?.removeAttribute("aria-busy");
    }
  }

  customElements.define("ritmica-loading-watch", LoadingWatch);

  // The navigation skeleton follows the first server-rendered sidebar. Restore the
  // saved rail width as soon as the shell appears, before the async module runs.
  class SidebarWatch extends HTMLElement {
    connectedCallback() {
      const root = document.documentElement;
      const shell = this.closest(".work-shell");
      if (root.matches(".work-sidebar-loading,.work-sidebar-ready")) {
        try {
          shell?.classList.toggle("journal-rail-compact", sessionStorage.getItem("work-rail-compact") === "true");
        } catch { /* Storage is optional. */ }
      }
      if (root.classList.contains("work-sidebar-loading")) {
        this.closest(".work-sidebar")?.setAttribute("aria-busy", "true");
      }
    }
  }

  customElements.define("ritmica-sidebar-watch", SidebarWatch);

  function finishSidebarLoading() {
    clearTimeout(sidebarTimer);
    sidebarFinished = true;
    root.classList.remove("work-sidebar-loading");
    for (const aside of document.querySelectorAll(".work-sidebar[aria-busy]")) {
      aside.removeAttribute("aria-busy");
    }
    if (!root.classList.contains("work-sidebar-ready")) {
      root.classList.add("work-sidebar-failed");
      performance.mark("ritmica-workplace-sidebar-failed");
      for (const shell of document.querySelectorAll(".work-shell.journal-rail-compact")) {
        shell.classList.remove("journal-rail-compact");
      }
    }
    revealShell();
  }

  window.addEventListener("ritmica:sidebar-ready", finishSidebarLoading, {once: true});
  window.addEventListener("error", event => {
    if (event.target.id === "work-sidebar-module") finishSidebarLoading();
  }, true);
})();
