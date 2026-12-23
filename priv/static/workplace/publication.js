import {chooseFrame} from "./photo-upload.js";
import {t} from "./translations.js";

export const publicationForms = {
  mounted() {
    this.el.querySelector("details").open = window.matchMedia("(min-width: 741px)").matches;
  }
};

export const publicationWorkbench = {
  mounted() {
    const dirty = () => !this.el.hasAttribute("data-location-editor") && this.el.closest("[data-unsaved=true]");
    this.guard = event => {
      const link = event.target.closest("a[href]");
      if (!link || !dirty() || link.target === "_blank") return;
      const next = new URL(link.href);
      if (next.pathname === location.pathname && next.searchParams.get("form") === this.el.id.split("-")[2] &&
          next.searchParams.get("branch") === (this.el.dataset.branch ?? null)) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      const notice = this.el.querySelector("[data-discard-warning]");
      notice.hidden = false;
      notice.focus();
    };
    this.unload = event => { if (dirty()) event.preventDefault(); };
    window.addEventListener("beforeunload", this.unload);
    window.addEventListener("click", this.guard, true);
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
    window.removeEventListener("beforeunload", this.unload);
    window.removeEventListener("click", this.guard, true);
    this.mobile?.removeEventListener("change", this.onWidth);
  }
};

export const pageCover = {
  mounted() {
    this.el.addEventListener("click", async event => {
      const opener = event.target.closest("[data-cover-new],[data-cover-original]");
      if (event.target.closest('[phx-click="remove-media"]')) this.choice = null;
      if (!opener) return;
      const choice = this.choice = Symbol();
      const current = () => choice === this.choice && this.el.isConnected;
      const error = this.el.querySelector("[data-gallery-error]");
      error.textContent = "";
      const edit = async (file, previous) => {
        if (!current()) return;
        if (file.size > 10000000) {
          error.textContent = t("Выберите изображение до 10 МБ.");
          return;
        }
        const frame = await chooseFrame(this.el, file, previous, opener);
        if (!frame || !current()) return;
        this.pushEvent("cover-frame", {form: this.el.dataset.form, frame}, () => {
          if (current()) this.upload("cover", [file]);
        });
      };
      if (opener.dataset.coverOriginal) {
        try {
          const result = await fetch(opener.dataset.coverOriginal, {cache: "no-store"});
          if (!result.ok) throw new Error();
          const bytes = await result.arrayBuffer();
          const ext = ({137: "png", 255: "jpeg", 82: "webp"})[new Uint8Array(bytes)[0]];
          await edit(new File([bytes], "cover." + ext, {type: "image/" + ext}), JSON.parse(result.headers.get("x-cover-frame")));
        } catch {
          if (current()) error.textContent = t("Не удалось открыть оригинал. Повторите попытку.");
        }
      } else {
        const picker = document.createElement("input");
        picker.type = "file";
        picker.accept = "image/png,image/jpeg,image/webp";
        picker.onchange = () => picker.files[0] && edit(picker.files[0], null);
        picker.click();
      }
    });
  }
};
