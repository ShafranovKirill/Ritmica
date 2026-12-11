import {sortableOrder} from "./sortable-order.js";

function readFile(file) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve({data: reader.result});
    reader.onerror = reject;
    reader.readAsDataURL(file);
  });
}

export const photoGallery = {
  mounted() {
    this.seed = this.el.dataset.photos;
    const list = this.el.querySelector("[data-gallery-list]");
    const template = this.el.querySelector("template");
    const payload = this.el.querySelector("input[type=hidden]");
    const picker = this.el.querySelector("input[type=file]");
    const error = this.el.querySelector("[data-gallery-error]");
    const add = photo => {
      const row = template.content.firstElementChild.cloneNode(true);
      row.photo = photo;
      row.querySelector("img").src = photo.data;
      const purpose = row.querySelector("[data-directions-photo]");
      if (purpose) {
        purpose.checked = photo.purpose === "directions";
        purpose.onchange = () => { photo.purpose = purpose.checked ? "directions" : "gallery"; sync(); };
      }
      list.append(row);
    };
    const sync = () => {
      payload.value = JSON.stringify(Array.from(list.children, row => {
        const {id, purpose, data} = row.photo;
        return id ? {id, purpose} : {data, purpose};
      }));
      payload.disabled = false;
      payload.dispatchEvent(new Event("input", {bubbles:true}));
    };
    JSON.parse(this.el.dataset.photos).forEach(add);
    const order = sortableOrder({
      rows:".photo-gallery-row", handle:"[data-photo-grip]",
      move(_, row, target) {
        const down = row.compareDocumentPosition(target) & Node.DOCUMENT_POSITION_FOLLOWING;
        list.insertBefore(row, down ? target.nextElementSibling : target);
        row.querySelector("[data-photo-grip]").focus();
        sync();
      }
    });
    this.order = {el:list};
    order.mounted.call(this.order);
    const form = picker.closest("form");
    const guard = event => {
      if (picker.disabled) { event.preventDefault(); event.stopImmediatePropagation(); }
    };
    form?.addEventListener("submit", guard, true);
    this.cleanup = () => {
      order.destroyed.call(this.order);
      form?.removeEventListener("submit", guard, true);
    };
    list.onclick = event => {
      const button = event.target.closest("[data-remove-photo]");
      if (!button) return;
      const row = button.closest(".photo-gallery-row");
      const next = row.nextElementSibling || row.previousElementSibling;
      row.remove();
      (next?.querySelector("[data-remove-photo]") || picker).focus();
      sync();
    };
    picker.onchange = async () => {
      const files = Array.from(picker.files);
      picker.value = "";
      if (!files.length) return;
      picker.disabled = true;
      error.textContent = "";
      try {
        if (files.length + list.children.length > 12 || files.some(f =>
          f.size > 512000 || !["image/png","image/jpeg","image/webp"].includes(f.type))) throw new Error();
        const photos = await Promise.all(files.map(readFile));
        if (this.el.isConnected) { photos.forEach(add); sync(); }
      } catch {
        error.textContent = this.el.dataset.invalid;
      } finally { picker.disabled = false; }
    };
  },
  updated() {
    if (this.seed !== this.el.dataset.photos) {
      this.cleanup();
      this.el.querySelector("[data-gallery-list]").replaceChildren();
      this.el.querySelector("input[type=hidden]").disabled = true;
      photoGallery.mounted.call(this);
    }
  },
  destroyed() { this.cleanup(); }
};
