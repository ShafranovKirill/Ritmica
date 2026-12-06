import Sortable from "../vendor/sortablejs/sortable.esm.js";

export const categoryOrder = {
  mounted() {
    this.sortable = Sortable.create(this.el, {
      handle: "[data-category-grip]",
      draggable: "[data-category]",
      animation: matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 160,
      forceFallback: true,
      fallbackTolerance: 4,
      ghostClass: "category-drop-slot",
      fallbackClass: "category-drag-preview",
      onStart: () => { this.originalRows = Array.from(this.el.querySelectorAll(":scope > [data-category]:not(.category-drag-preview)")); },
      onEnd: ({item, oldIndex, newIndex}) => {
        if (oldIndex === newIndex) return;
        const target = this.originalRows[newIndex];
        // Restore the server order before LiveView applies its keyed DOM patch.
        this.el.insertBefore(item, this.originalRows[oldIndex + 1] || null);
        this.move(item, target);
      }
    });

    this.onKey = event => {
      if (!event.target.closest("[data-category-grip]") || !(event.altKey && ["ArrowUp", "ArrowDown"].includes(event.key))) return;
      event.preventDefault();
      const row = event.target.closest("[data-category]");
      this.move(row, event.key === "ArrowUp" ? row.previousElementSibling : row.nextElementSibling);
    };
    this.el.addEventListener("keydown", this.onKey);
  },

  move(row, target) {
    if (target) this.pushEvent("move-category", {source: row.dataset.category, target: target.dataset.category});
  },

  destroyed() {
    this.el.removeEventListener("keydown", this.onKey);
    this.sortable.destroy();
  }
};
