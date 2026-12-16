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
    const rows = () => Array.from(list.children);
    const target = () => Number(this.el.dataset.target);
    const drop = ref => {
      if (ref && this.el.isConnected) this.pushEventTo(target(), "drop-photo", {ref});
    };
    const stage = async photo => {
      const [result] = await this.pushEventTo(target(), "stage-photo", {
        data: photo.data, ref: photo.ref || null,
      });
      const ref = result?.value?.reply?.ref;
      if (!ref) throw new Error("Photo draft unavailable");
      photo.ref = ref;
    };

    const add = photo => {
      const row = template.content.firstElementChild.cloneNode(true);
      row.photo = photo;
      row.querySelector("img").src = photo.data;
      const purpose = row.querySelector("[data-directions-photo]");
      if (purpose) {
        purpose.checked = photo.purpose === "directions";
        purpose.onchange = () => {
          photo.purpose = purpose.checked ? "directions" : "gallery";
          sync();
        };
      }
      list.append(row);
    };

    const sync = () => {
      payload.value = JSON.stringify(rows().map(({photo}) => {
        const {id, purpose, ref} = photo;
        return id ? {id, purpose} : {ref, purpose};
      }));
      payload.disabled = false;
      payload.dispatchEvent(new Event("input", {bubbles: true}));
    };

    const stageAll = async (photos, onSuccess) => {
      if (!photos.length) return;
      picker.disabled = true;
      error.textContent = "";
      try {
        for (const photo of photos) {
          if (!this.el.isConnected) return;
          await stage(photo);
        }
        if (this.el.isConnected) onSuccess();
      } catch {
        error.textContent = this.el.dataset.unavailable;
      } finally {
        picker.disabled = false;
      }
    };

    JSON.parse(this.seed).forEach(add);
    const copyFrom = this.el.dataset.copyFrom;
    if (copyFrom && !this.copied) {
      this.copied = true;
      const source = document.getElementById(copyFrom);
      const photos = Array.from(source?.querySelector("[data-gallery-list]")?.children || [], row => ({
        data: row.photo.data, purpose: "gallery",
      }));
      if (source) list.replaceChildren();
      photos.forEach(add);
      this.needsStage = photos.length > 0;
      stageAll(photos, () => {
        this.needsStage = false;
        sync();
      });
    }

    const order = sortableOrder({
      rows: ".photo-gallery-row", handle: "[data-photo-grip]",
      move(_, row, next) {
        const down = row.compareDocumentPosition(next) & Node.DOCUMENT_POSITION_FOLLOWING;
        list.insertBefore(row, down ? next.nextElementSibling : next);
        row.querySelector("[data-photo-grip]").focus();
        sync();
      }
    });
    this.order = {el: list};
    order.mounted.call(this.order);
    const form = picker.closest("form");
    const guard = event => {
      if (picker.disabled || this.needsStage) {
        event.preventDefault();
        event.stopImmediatePropagation();
        if (!picker.disabled) this.restorePhotos();
      }
    };
    form?.addEventListener("submit", guard, true);
    this.cleanup = () => {
      order.destroyed.call(this.order);
      form?.removeEventListener("submit", guard, true);
    };
    this.discard = () => rows().forEach(row => drop(row.photo.ref));
    this.restorePhotos = () => {
      const photos = rows().map(row => row.photo).filter(photo => !photo.id);
      this.needsStage = photos.length > 0;
      stageAll(photos, () => {
        this.needsStage = false;
        sync();
      });
    };
    list.onclick = event => {
      const button = event.target.closest("[data-remove-photo]");
      if (!button || picker.disabled) return;
      const row = button.closest(".photo-gallery-row");
      const next = row.nextElementSibling || row.previousElementSibling;
      drop(row.photo.ref);
      row.remove();
      (next?.querySelector("[data-remove-photo]") || picker).focus();
      if (this.needsStage) this.restorePhotos();
      sync();
    };
    picker.onchange = async () => {
      const files = Array.from(picker.files);
      picker.value = "";
      if (!files.length) return;
      const types = ["image/png", "image/jpeg", "image/webp"];
      if (files.length + list.children.length > 12 || files.some(file => file.size > 512000 || !types.includes(file.type))) {
        error.textContent = this.el.dataset.invalid;
        return;
      }
      picker.disabled = true;
      try {
        const photos = await Promise.all(files.map(readFile));
        await stageAll(photos, () => {
          photos.forEach(add);
          sync();
        });
        // If a member of the batch failed, release any earlier staged photos.
        const placed = new Set(rows().map(row => row.photo));
        photos.filter(photo => !placed.has(photo)).forEach(photo => drop(photo.ref));
      } catch {
        error.textContent = this.el.dataset.unavailable;
      } finally {
        picker.disabled = false;
      }
    };
  },
  updated() {
    if (this.seed !== this.el.dataset.photos) {
      this.discard();
      this.cleanup();
      this.needsStage = false;
      this.el.querySelector("[data-gallery-list]").replaceChildren();
      this.el.querySelector("input[type=hidden]").disabled = true;
      photoGallery.mounted.call(this);
    }
  },
  reconnected() {
    this.restorePhotos();
  },
  destroyed() {
    this.cleanup();
  },
};
