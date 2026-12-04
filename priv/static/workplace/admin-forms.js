export const adminForms = {
  mounted() {
    this.dirty = new Set();
    this.isEditor = (form) => form?.matches('[data-admin-editor]');
    this.onInput = (event) => {
      const form = event.target.form;
      if (this.isEditor(form)) this.dirty.add(form.id);
    };
    this.onOpenDialog = event => {
      const button = event.target.closest("[data-open-admin-dialog]");
      if (!button) return;
      const dialog = document.getElementById(button.dataset.openAdminDialog);
      if (dialog instanceof HTMLDialogElement && this.el.contains(dialog)) dialog.showModal();
    };
    this.el.addEventListener("click", this.onOpenDialog);
    this.onCopy = async (event) => {
      const button = event.target.closest("[data-copy-field]");
      if (!button) return;

      const field = document.getElementById(button.dataset.copyField);
      const feedback = this.el.querySelector("[data-copy-feedback]");
      if (!field || !feedback) return;
      try {
        await navigator.clipboard.writeText(field.value);
        feedback.textContent = "Скопировано.";
      } catch {
        field.focus();
        field.select();
        feedback.textContent = "Скопируйте выделенное значение.";
      }
    };
    this.el.addEventListener("click", this.onCopy);
    this.onNavigate = (event) => {
      const link = event.target.closest('a[data-phx-link]');
      if (!link || !this.hasChanges()) return;
      if (window.confirm("Перейти без сохранения изменений?")) {
        this.dirty.clear();
      } else {
        event.preventDefault();
        event.stopPropagation();
      }
    };
    this.filterValues = new WeakMap();
    this.rememberFilter = (event) => {
      const input = event.target;
      if (input.form?.matches("[data-admin-filter]")) this.filterValues.set(input, input.value);
    };
    this.confirmFilter = (event) => {
      const input = event.target;
      if (!input.form?.matches("[data-admin-filter]") || !this.hasChanges()) return;
      if (window.confirm("Сменить выборку без сохранения изменений?")) {
        this.dirty.clear();
        this.filterValues.set(input, input.value);
      } else {
        input.value = this.filterValues.get(input) ?? input.defaultValue;
        event.stopPropagation();
      }
    };
    this.onUnload = (event) => {
      if (!this.hasChanges()) return;
      event.preventDefault();
      event.returnValue = "";
    };
    this.el.addEventListener("focusin", this.rememberFilter);
    this.el.addEventListener("input", this.confirmFilter, true);
    this.el.addEventListener("change", this.confirmFilter, true);
    this.el.addEventListener("input", this.onInput);
    this.el.addEventListener("change", this.onInput);
    this.el.addEventListener("click", this.onNavigate, true);
    window.addEventListener("beforeunload", this.onUnload);
    this.handleEvent("admin:saved", ({ id, reset }) => {
      this.dirty.delete(id);
      if (reset) document.getElementById(id)?.reset();
    });
    this.handleEvent("admin:invalid", ({ id }) => {
      requestAnimationFrame(() => document.getElementById(id)?.querySelector('[aria-invalid="true"]')?.focus());
    });
  },

  hasChanges() {
    return [...this.dirty].some((id) => document.getElementById(id));
  },

  destroyed() {
    this.el.removeEventListener("focusin", this.rememberFilter);
    this.el.removeEventListener("input", this.confirmFilter, true);
    this.el.removeEventListener("change", this.confirmFilter, true);
    this.el.removeEventListener("input", this.onInput);
    this.el.removeEventListener("change", this.onInput);
    this.el.removeEventListener("click", this.onNavigate, true);
    this.el.removeEventListener("click", this.onOpenDialog);
    this.el.removeEventListener("click", this.onCopy);
    window.removeEventListener("beforeunload", this.onUnload);
  }
};
