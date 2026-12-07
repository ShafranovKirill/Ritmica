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

export const StaffDescription = {
  mounted() {
    const input = this.el.querySelector("input[type=hidden]");
    this.root = createRoot(this.el.querySelector("[data-surface]"));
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
  destroyed() { this.root.unmount(); },
};

export { mountServicePhoto } from "./service-photo";
export { showConfirmation } from "./shadcn/confirmation";
