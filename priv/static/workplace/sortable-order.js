import Sortable from "../vendor/sortablejs/sortable.esm.js";

export function sortableOrder({rows, handle, move}) {
  return {
    mounted() {
      this.sortable = Sortable.create(this.el, {
        draggable: rows,
        handle,
        animation: matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 160,
        forceFallback: true,
        fallbackTolerance: 4,
        ghostClass: "order-drop-slot",
        fallbackClass: "order-drag-preview",
        onChoose: () => { this.originalRows = Array.from(this.el.children); },
        onMove: ({related}) => related === this.el || related.matches(rows),
        onEnd: ({item, oldIndex, newIndex}) => {
          if (oldIndex === newIndex) return;
          const target = this.originalRows[newIndex];
          // LiveView owns the order and must patch from its original DOM.
          const next = this.originalRows[oldIndex + 1];
          this.el.insertBefore(item, next?.parentElement === this.el ? next : null);
          if (target?.matches(rows)) move(this, item, target);
        }
      });

      this.onKey = event => {
        if (!event.altKey || !["ArrowUp", "ArrowDown"].includes(event.key)) return;
        const grip = event.target.closest(handle);
        const row = grip?.closest(rows);
        if (!row) return;
        event.preventDefault();
        const target = event.key === "ArrowUp" ? row.previousElementSibling : row.nextElementSibling;
        if (target?.matches(rows)) {
          move(this, row, target);
        }
      };
      this.el.addEventListener("keydown", this.onKey);
    },

    destroyed() {
      this.el.removeEventListener("keydown", this.onKey);
      this.sortable.destroy();
    }
  };
}
