import { Editor } from "@tiptap/core";
import StarterKit from "@tiptap/starter-kit";

export const StaffDescription = {
  mounted() {
    const input = this.el.querySelector("input[type=hidden]");
    let content = {type: "doc", content: input.value.split("\n").map(line => ({
      type: "paragraph", content: line ? [{type: "text", text: line}] : []
    }))};
    if (input.value.startsWith("tiptap:")) {
      try { const doc = JSON.parse(input.value.slice(7)); if (doc.type === "doc") content = doc; } catch {}
    }
    this.editor = new Editor({
      element: this.el.querySelector("[data-surface]"), content,
      extensions: [StarterKit.configure({code: false, codeBlock: false, horizontalRule: false, heading: {levels: [3]}, link: {openOnClick: false}})],
      editorProps: {attributes: {role:"textbox","aria-multiline":"true","aria-label":this.el.dataset.label}},
      onUpdate: ({editor}) => {
        input.value = editor.isEmpty ? "" : "tiptap:" + JSON.stringify(editor.getJSON());
        input.dispatchEvent(new Event("input", {bubbles:true}));
      }
    });
    this.el.querySelector("[data-link-panel] input").addEventListener("input", event => event.target.setCustomValidity(""));
    this.el.addEventListener("click", event => {
      const button = event.target.closest("[data-format]");
      if (!button) return;
      const chain = this.editor.chain().focus();
      const command = button.dataset.format;
      if (command === "link") {
        const box = this.el.querySelector("[data-link-panel]");
        const field = box.querySelector("input");
        if (box.hidden) {
          field.value = this.editor.getAttributes("link").href || "";
          box.hidden = false;
          field.focus();
          return;
        }
        const url = field.value.trim();
        if (url && !/^https?:\/\//i.test(url)) { field.setCustomValidity(this.el.dataset.invalidLink); field.reportValidity(); return; }
        field.setCustomValidity("");
        box.hidden = true;
        if (url === "") chain.extendMarkRange("link").unsetLink().run();
        else if (/^https?:\/\//i.test(url || "")) chain.extendMarkRange("link").setLink({href:url}).run();
      } else if (command === "heading") chain.toggleHeading({level:3}).run();
      else chain[command]().run();
    });
  },
  destroyed() { this.editor.destroy(); }
};
