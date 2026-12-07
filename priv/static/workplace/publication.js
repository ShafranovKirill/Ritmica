import {t} from "./translations.js";
export const publicationForms = {
  mounted() {
    this.el.querySelector("details").open = window.matchMedia("(min-width: 741px)").matches;
  }
};

export const publicationWorkbench = {
  mounted() {
    this.toggle = this.el.querySelector("[data-preview-switch]");
    if (!this.toggle) return;

    this.mobile = window.matchMedia("(max-width: 980px)");
    this.restoreEditor = () => {
      this.el.removeAttribute("data-view-preview");
      this.syncToggle();
      if (this.previousField?.isConnected) this.previousField.focus({preventScroll: true});
      window.scrollTo(0, this.editorScroll);
    };
    this.onWidth = () => {
      if (!this.mobile.matches && this.el.hasAttribute("data-view-preview")) this.restoreEditor();
    };
    this.mobile.addEventListener("change", this.onWidth);
    this.el.addEventListener("focusin", event => {
      if (event.target.closest("[data-editor-pane]")) this.previousField = event.target;
    });
    this.toggle.addEventListener("click", () => {
      if (this.el.hasAttribute("data-view-preview")) {
        this.restoreEditor();
      } else {
        this.editorScroll = window.scrollY;
        this.el.setAttribute("data-view-preview", "");
        this.syncToggle();
        this.toggle.scrollIntoView({block: "nearest"});
      }
    });
  },

  syncToggle() {
    if (!this.toggle) return;
    const preview = this.el.hasAttribute("data-view-preview");
    this.toggle.textContent = preview ? t("Редактор") : t("Предпросмотр");
    this.toggle.setAttribute("aria-expanded", String(preview));
  },

  updated() {
    this.syncToggle();
  },

  destroyed() {
    this.mobile?.removeEventListener("change", this.onWidth);
  }
};
