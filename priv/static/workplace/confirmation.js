import {t} from "./translations.js";

let pending = false;

export async function askConfirmation(title, options = {}) {
  if (pending) return false;
  pending = true;
  try {
    const {showConfirmation} = await import("../vendor/staff-description.js");
    return await showConfirmation({title, cancel:t("Отмена"), action:t("Подтвердить"), ...options});
  } finally {
    pending = false;
  }
}

export function installActionConfirmations() {
  let approved;
  document.addEventListener("click", async event => {
    const trigger = event.target.closest("[data-confirm]");
    if (!trigger || !trigger.dataset.confirm || trigger === approved) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    const message = trigger.dataset.confirm;
    const action = trigger.textContent.trim();
    if (await askConfirmation(message, {action}) && trigger.isConnected &&
        !trigger.disabled && trigger.dataset.confirm === message && trigger.textContent.trim() === action) {
      approved = trigger;
      try { trigger.click(); } finally { approved = null; }
    }
  }, true);
}

export const moduleConfirmation = {
  async mounted() {
    this.abort = new AbortController();
    const source = this.el;
    const button = source.querySelector("[phx-click=confirm-blocks]");
    const rows = Array.from(source.querySelectorAll("dl > div"), row =>
      [row.querySelector("dt").textContent, row.querySelector("dd").textContent]);
    const confirmed = await askConfirmation(source.querySelector("h2").textContent, {
      description:source.querySelector("p")?.textContent,
      rows, action:button.textContent.trim(), signal:this.abort.signal
    });
    if (source.isConnected && !this.abort.signal.aborted) {
      (confirmed ? button : source.querySelector("[data-group-close]")).click();
    }
  },
  destroyed() {
    this.abort.abort();
    requestAnimationFrame(() => document.getElementById(this.el.dataset.returnFocus)?.focus());
  }
};
