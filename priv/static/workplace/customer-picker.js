export const customerPickerResults = {
  mounted() {
    this.onQueryChange = event => {
      if (event.target.id !== this.el.dataset.inputId) return;
      this.pendingQuery = event.target.value.trim();
      this.syncResults();
    };
    this.guardSelection = event => {
      this.syncResults();
      if (this.el.hidden) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
    };
    document.addEventListener("input", this.onQueryChange, true);
    document.addEventListener("change", this.onQueryChange, true);
    this.el.addEventListener("click", this.guardSelection, true);
    this.syncResults();
  },
  updated() { this.syncResults(); },
  reconnected() { this.syncResults(); },
  destroyed() {
    document.removeEventListener("input", this.onQueryChange, true);
    document.removeEventListener("change", this.onQueryChange, true);
    this.el.removeEventListener("click", this.guardSelection, true);
  },
  syncResults() {
    const {inputId, query, resultsReady} = this.el.dataset;
    const input = document.getElementById(inputId);
    // Keep an unacknowledged query across LiveView patches with earlier replies.
    if (this.pendingQuery === query) this.pendingQuery = undefined;
    this.el.hidden = resultsReady !== "true" ||
      input?.value.trim() !== query ||
      (this.pendingQuery !== undefined && this.pendingQuery !== query);
  }
};
