(() => {
  const floating = [...document.querySelectorAll('[data-ritmica-style="floating"] > [data-ritmica-open]')];
  function placeFloatingButtons() {
    const offsets = new Map();
    for (const button of floating) {
      const corner = button.parentElement.dataset.ritmicaCorner;
      const offset = offsets.get(corner) || 0;
      button.style.setProperty("--ritmica-offset", offset + "px");
      offsets.set(corner, offset + button.offsetHeight + 8);
    }
  }

  if (floating.length && !floating[0].hasAttribute("data-ritmica-positioned")) {
    const observer = new ResizeObserver(placeFloatingButtons);
    for (const button of floating) {
      button.dataset.ritmicaPositioned = "";
      observer.observe(button);
    }
    placeFloatingButtons();
  }

  for (const widget of document.querySelectorAll(":is([data-ritmica-booking], [data-ritmica-inline]):not([data-ritmica-ready])")) {
    const dialog = widget.querySelector("dialog");
    const frame = widget.matches("iframe") ? widget : widget.querySelector("iframe");
    if (!frame) continue;

    const origin = new URL(frame.src).origin;
    const trigger = widget.querySelector("button[aria-haspopup=dialog]");
    let opener;
    let dirty = false;
    let language = "ru";
    const delivered = new Set();

    widget.dataset.ritmicaReady = "";
    const connect = () => frame.contentWindow.postMessage({type: "ritmica:connect", version: 1}, origin);
    frame.addEventListener("load", connect);
    connect();

    const close = () => {
      const message = language === "en" ? "Close without booking?" : "Закрыть без записи?";
      if (!dirty || window.confirm(message)) dialog.close();
    };
    if (dialog) {
      widget.dataset.ritmicaFocus = "pointer";
      document.addEventListener("keydown", event => {
        if (event.key === "Tab") widget.dataset.ritmicaFocus = "keyboard";
      }, true);
      document.addEventListener("pointerdown", () => {
        widget.dataset.ritmicaFocus = "pointer";
      }, {capture: true, passive: true});

      widget.addEventListener("click", event => {
        if (event.target.closest('form[method="dialog"] button')) {
          event.preventDefault();
          close();
        }
      });
      document.addEventListener("click", event => {
        const button = event.target.closest("[data-ritmica-open]");
        const external = button && !button.closest("[data-ritmica-booking]") &&
          button.dataset.ritmicaOpen === widget.dataset.ritmicaBooking;
        if (!dialog.open && (external || (trigger && trigger.contains(event.target)))) {
          event.preventDefault();
          opener = button;
          dialog.showModal();
          document.documentElement.classList.add("ritmica-booking-open");
          connect();
        }
      });
      dialog.addEventListener("cancel", event => {
        event.preventDefault();
        close();
      });
      dialog.addEventListener("close", () => {
        if (!document.querySelector("dialog[data-ritmica-modal][open]")) {
          document.documentElement.classList.remove("ritmica-booking-open");
        }
        opener?.focus({preventScroll: true});
      });
      dialog.dataset.ritmicaModal = "";
    }

    window.addEventListener("message", event => {
      if (event.source !== frame.contentWindow || event.origin !== origin) return;
      const data = event.data;
      if (data?.version !== 1) return;
      if (data.type === "ritmica:dirty" && typeof data.value === "boolean") {
        dirty = data.value;
        language = data.language === "en" ? "en" : "ru";
      }
      if (data.type === "ritmica:close-booking" && dialog?.open) close();

      if (data.type === "ritmica:booking-confirmed" && Number.isSafeInteger(data.form_id) &&
          Number.isSafeInteger(data.version_id) && typeof data.result_key === "string" &&
          /^[a-f0-9]{64}$/.test(data.result_key) && !delivered.has(data.result_key)) {
        delivered.add(data.result_key);
        widget.dispatchEvent(new CustomEvent(data.type, {bubbles: true, detail: {
          form_id: data.form_id, version_id: data.version_id, result_key: data.result_key
        }}));
      }
    });
  }
})();
