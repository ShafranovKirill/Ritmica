import { createElement } from "react";
import { createRoot } from "react-dom/client";
import { SimpleEditor } from "./simple-editor";

function initialContent(value) {
  if (value.startsWith("tiptap:")) {
    try {
      const doc = JSON.parse(value.slice(7));
      if (doc?.type === "doc" && Array.isArray(doc.content)) return doc;
    } catch {
      // Preserve an old plain-text biography that starts with the format prefix.
    }
  }
  return {
    type: "doc",
    content: value.split("\n").map(line => ({
      type: "paragraph",
      content: line ? [{type: "text", text: line}] : [],
    })),
  };
}

function syncFieldAccessibility(el) {
  const editor = el.querySelector('[role="textbox"]');
  if (!editor) return;
  const {hintId, errorId} = el.dataset;
  const describedBy = [hintId, errorId].filter(Boolean).join(" ");
  if (describedBy) editor.setAttribute("aria-describedby", describedBy);
  else editor.removeAttribute("aria-describedby");
  if (errorId) editor.setAttribute("aria-invalid", "true");
  else editor.removeAttribute("aria-invalid");
}

export const StaffDescription = {
  mounted() {
    const input = this.el.querySelector("input[type=hidden]");
    const surface = this.el.querySelector("[data-surface]");
    this.accessibility = new MutationObserver(() => syncFieldAccessibility(this.el));
    this.accessibility.observe(surface, {childList: true, subtree: true});
    this.root = createRoot(surface);
    this.root.render(createElement(SimpleEditor, {
      content: initialContent(input.value),
      label: this.el.dataset.label,
      toolbarLabel: this.el.dataset.toolbar,
      onUpdate(value) {
        input.value = value;
        input.dispatchEvent(new Event("input", { bubbles: true }));
      },
    }));
  },
  updated() { syncFieldAccessibility(this.el); },
  destroyed() {
    this.accessibility.disconnect();
    this.root.unmount();
  },
};

export { mountServicePhoto } from "./service-photo";
export { showConfirmation } from "./shadcn/confirmation";
