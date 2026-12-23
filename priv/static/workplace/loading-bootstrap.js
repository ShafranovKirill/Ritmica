// Run before first paint. The fallback stays available if this script cannot load.
(() => {
  const selector = ".work-client-region:not(.work-client-ready,.work-client-failed)";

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
      this.timer = setTimeout(() => {
        if (region.isConnected && region.matches(selector)) {
          region.classList.add("work-client-failed");
        }
        this.stop();
      }, 8000);
    }

    disconnectedCallback() { this.stop(); }

    stop() {
      clearTimeout(this.timer);
      this.observer?.disconnect();
      this.region?.removeAttribute("aria-busy");
    }
  }

  customElements.define("ritmica-loading-watch", LoadingWatch);
  document.documentElement.classList.add("work-client-loading");
})();
