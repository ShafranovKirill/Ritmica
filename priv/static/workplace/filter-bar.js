import {positionMenu} from "./select-menu.js";

function dateLabel(value) {
  return value.split("-").reverse().join(".");
}

export const filterSelect = {
  mounted() {
    this.trigger = this.el.querySelector("[role=combobox]");
    this.list = this.el.querySelector("[role=listbox]");
    this.place = event => {
      if (this.list.matches(":popover-open") && !(event.target instanceof Node && this.list.contains(event.target))) positionMenu(this.trigger, this.list);
    };
    this.onChange = () => this.updated();
    this.onInvalid = () => {
      if (this.el.dataset.state === "closed") this.trigger.click();
    };
    this.el.addEventListener("invalid", this.onInvalid, true);
    this.onKeydown = event => {
      if (event.target === this.trigger && event.key === "ArrowDown" && this.el.dataset.state === "closed") {
        event.preventDefault();
        this.trigger.click();
      }
      if (event.key === "Escape" && this.el.dataset.state === "open") {
        event.preventDefault();
        event.stopPropagation();
        this.liveSocket.execJS(this.el, this.el.getAttribute("x-hide-select"));
        this.trigger.focus();
      }
      if (this.list.contains(event.target) && event.key === "Enter") {
        event.preventDefault();
        event.target.click();
      }
    };
    this.el.addEventListener("change", this.onChange);
    this.el.addEventListener("keydown", this.onKeydown);

    this.observer = new MutationObserver(() => this.syncOpen());
    this.observer.observe(this.el, {attributes: true, attributeFilter: ["data-state"]});
    this.updated();
  },

  updated() {
    for (const option of this.list.querySelectorAll("[role=option]")) {
      const input = option.querySelector("input");
      const selected = input.checked;
      input.setCustomValidity(selected && input.value === "" ? this.el.dataset.requiredMessage || "" : "");
      option.setAttribute("aria-selected", String(selected));
      if (selected) {
        this.trigger.querySelector(".select-value").dataset.content = option.dataset.filterSelectOption;
        const avatar = option.parentElement.querySelector(":scope > .staff-avatar");
        const current = this.trigger.querySelector(".staff-avatar");
        if (avatar && !avatar.isEqualNode(current)) {
          current?.remove();
          this.trigger.prepend(avatar.cloneNode(true));
        } else if (!avatar) {
          current?.remove();
        }
      }
    }
    this.syncOpen();
  },

  syncOpen() {
    const open = this.el.dataset.state === "open";
    this.trigger.setAttribute("aria-expanded", String(open));
    const focusInList = this.list.contains(document.activeElement);
    if (open && !this.list.matches(":popover-open")) {
      this.list.showPopover();
      positionMenu(this.trigger, this.list);
      window.addEventListener("resize", this.place);
      document.addEventListener("scroll", this.place, true);
    } else if (!open && this.list.matches(":popover-open")) {
      this.list.hidePopover();
      window.removeEventListener("resize", this.place);
      document.removeEventListener("scroll", this.place, true);
    }
    if (open && !focusInList) {
      const current = this.list.querySelector("input:checked") || this.list.querySelector("input");
      current?.focus({preventScroll: true});
      current?.closest("[role=option]")?.scrollIntoView({block: "nearest"});
    } else if (!open && focusInList) {
      this.trigger.focus();
    }
  },

  destroyed() {
    window.removeEventListener("resize", this.place);
    document.removeEventListener("scroll", this.place, true);
    this.observer.disconnect();
    this.el.removeEventListener("invalid", this.onInvalid, true);
    this.el.removeEventListener("change", this.onChange);
    this.el.removeEventListener("keydown", this.onKeydown);
  }
};

export const filterPeriod = {
  mounted() {
    this.trigger = this.el.querySelector("[data-period-trigger]");
    this.panel = this.el.querySelector("[data-period-panel]");
    this.custom = this.el.querySelector("[data-period-custom]");
    this.customToggle = this.el.querySelector("[data-period-custom-toggle]");

    this.onClick = event => {
      if (event.target.closest("[data-period-custom-toggle]")) {
        this.showCustom(this.custom.hidden);
        return;
      }

      if (event.target.closest("[data-period-done]")) {
        this.close();
        return;
      }

      const preset = event.target.closest("button[data-period-from]");
      if (!preset) return;

      const [from, to] = this.el.querySelectorAll("input[type=date]");
      from.value = preset.dataset.periodFrom;
      to.value = preset.dataset.periodTo;
      to.dispatchEvent(new Event("change", {bubbles: true}));
      this.close();
    };
    this.onInput = () => this.updated();
    this.onInvalid = () => this.openCustom();
    this.onKeydown = event => {
      if (event.key !== "Escape" || this.panel.dataset.state !== "open") return;
      event.preventDefault();
      event.stopPropagation();
      this.close();
    };

    this.el.addEventListener("click", this.onClick);
    this.el.addEventListener("input", this.onInput);
    this.el.addEventListener("change", this.onInput);
    this.el.addEventListener("invalid", this.onInvalid, true);
    this.el.addEventListener("keydown", this.onKeydown);

    this.observer = new MutationObserver(() => this.syncOpen());
    this.observer.observe(this.panel, {attributes: true, attributeFilter: ["data-state"]});
    this.syncOpen();
    this.updated();
  },

  updated() {
    const [from, to] = [...this.el.querySelectorAll("input[type=date]")].map(input => input.value);
    let selectedLabel;
    for (const preset of this.el.querySelectorAll("button[data-period-from]")) {
      const selected = from === preset.dataset.periodFrom && to === preset.dataset.periodTo;
      preset.setAttribute("aria-pressed", String(selected));
      if (selected) selectedLabel = preset.textContent.trim();
    }

    this.customToggle.setAttribute("aria-pressed", String(!selectedLabel && Boolean(from || to)));
    const label = this.el.querySelector("[data-period-value]");
    if (selectedLabel) {
      label.textContent = selectedLabel;
    } else if (!from && !to) {
      label.textContent = this.el.dataset.emptyLabel;
    } else if (from === to) {
      label.textContent = dateLabel(from);
    } else {
      label.textContent = `${dateLabel(from) || "…"} – ${dateLabel(to) || "…"}`;
    }

    if (this.el.querySelector("[aria-invalid=true]")) this.openCustom();
  },

  openCustom() {
    this.liveSocket.execJS(this.panel, this.panel.dataset.periodOpen);
    this.showCustom(true);
  },

  showCustom(open) {
    this.custom.hidden = !open;
    this.customToggle.setAttribute("aria-expanded", String(open));
  },

  syncOpen() {
    const open = this.panel.dataset.state === "open";
    this.trigger.setAttribute("aria-expanded", String(open));
    if (!open) this.showCustom(false);
  },

  close() {
    this.liveSocket.execJS(this.panel, this.panel.dataset.periodClose);
    this.trigger.focus();
  },

  destroyed() {
    this.observer.disconnect();
    this.el.removeEventListener("click", this.onClick);
    this.el.removeEventListener("input", this.onInput);
    this.el.removeEventListener("change", this.onInput);
    this.el.removeEventListener("invalid", this.onInvalid, true);
    this.el.removeEventListener("keydown", this.onKeydown);
  }
};
