// Give the reader a fresh reading interval after hover or keyboard focus leaves.
export const resultToast = {
  mounted() {
    this.schedule = () => {
      clearTimeout(this.timer);
      if (!this.el.isConnected || document.hidden || this.el.matches(":hover, :focus-within")) return;
      this.timer = setTimeout(() => {
        this.el.querySelector("button[phx-click]").click();
      }, 5000);
    };
    this.onFocusOut = () => queueMicrotask(this.schedule);
    this.el.addEventListener("pointerenter", this.schedule);
    this.el.addEventListener("pointerleave", this.schedule);
    this.el.addEventListener("focusin", this.schedule);
    this.el.addEventListener("focusout", this.onFocusOut);
    document.addEventListener("visibilitychange", this.schedule);
    this.schedule();
  },
  destroyed() {
    clearTimeout(this.timer);
    this.el.removeEventListener("pointerenter", this.schedule);
    this.el.removeEventListener("pointerleave", this.schedule);
    this.el.removeEventListener("focusin", this.schedule);
    this.el.removeEventListener("focusout", this.onFocusOut);
    document.removeEventListener("visibilitychange", this.schedule);
  }
};
