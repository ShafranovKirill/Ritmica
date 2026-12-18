export function connectParent(root, preview, locale, isDirty) {
  const frameOrigins = JSON.parse(root.dataset.frameOrigins || "[]");
  let parentOrigin;
  function notifyParent(type, data) {
    if (parentOrigin) window.parent.postMessage({type, version: 1, ...data}, parentOrigin);
  }

  if (!preview && window.parent !== window) {
    window.addEventListener("message", event => {
      if (event.source !== window.parent || event.data?.type !== "ritmica:connect" ||
          event.data.version !== 1 || (event.origin !== location.origin && !frameOrigins.includes(event.origin))) return;
      parentOrigin = event.origin;
      notifyParent("ritmica:dirty", {value: isDirty(), language: locale});
    });
    document.addEventListener("keydown", event => {
      if (event.key === "Escape" && root.dataset.mode === "modal" &&
          !event.defaultPrevented && !document.querySelector("dialog[open]")) {
        notifyParent("ritmica:close-booking");
      }
    });
  }

  return {notifyParent, connected: () => Boolean(parentOrigin)};
}
