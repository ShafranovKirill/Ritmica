// The canvas displays the exact square sent as a normalized crop. Browser EXIF
// orientation is applied first, followed by clockwise quarter-turns.
const clamp = (n, low, high) => Math.max(low, Math.min(high, n));

export const photoUpload = {
  mounted() {
    this.find = selector => this.el.querySelector(selector);
    this.canvas = this.find("[data-crop-preview]");
    this.dialog = this.find("[data-photo-crop]");
    this.preview = this.find("[data-photo-preview]");
    this.fileInput = this.find("[data-photo-file]");
    this.select = this.find("[data-photo-select]");
    this.recrop = this.find("[data-photo-recrop]");
    this.discard = this.find("[data-photo-discard]");
    this.retry = this.find("[data-photo-retry]");
    this.zoom = this.find("[data-crop-zoom]");
    this.draft = this.find("[data-photo-draft]");
    this.controller = new AbortController();
    const on = (el, event, fn) => el.addEventListener(event, fn, {signal: this.controller.signal});
    on(this.select, "click", () => this.fileInput.click());
    on(this.fileInput, "change", async () => {
      const file = this.fileInput.files[0];
      this.fileInput.value = "";
      if (!file) return;
      const formats = new Set(this.el.dataset.formats.split(","));
      if (!formats.has(file.type) || file.size > Number(this.el.dataset.maxBytes) || file.size === 0) {
        this.error(this.el.dataset.invalid);
        return;
      }
      this.busy(true);
      try {
        await this.openCrop(file, null, this.select);
      } finally {
        this.busy(false);
      }
    });
    this.el.closest("form").addEventListener("submit", event => {
      if (this.working || this.dialog.open) {
        event.preventDefault();
        event.stopImmediatePropagation();
      }
    }, {capture: true, signal: this.controller.signal});
    on(this.recrop, "click", async () => {
      this.busy(true);
      this.status(this.el.dataset.loading);
      this.error("");
      try {
        const original = await this.request("original", {});
        const response = await fetch(original.url, {signal: this.controller.signal, credentials: "omit"});
        if (!response.ok) throw new Error("original unavailable");
        await this.openCrop(await response.blob(), original.crop, this.recrop, true);
      } catch {
        this.error(this.el.dataset.error);
      } finally {
        this.busy(false);
        this.sync();
      }
    });
    on(this.discard, "click", async () => {
      try {
        await this.request("discard", {});
        this.setDraft("");
        this.sync();
      } catch {
        this.error(this.el.dataset.error);
      }
    });
    on(this.retry, "click", async () => {
      this.busy(true);
      try {
        await this.request("retry", {});
        this.error("");
      } catch {
        this.error(this.el.dataset.error);
      } finally {
        this.busy(false);
        this.sync();
      }
    });
    this.el.querySelectorAll("[data-crop-close]").forEach(button => on(button, "click", () => this.closeCrop()));
    on(this.dialog, "cancel", event => {
      event.preventDefault();
      event.stopPropagation();
      this.closeCrop();
    });
    on(this.find("[data-crop-apply]"), "click", () => this.apply());
    on(this.find("[data-crop-reset]"), "click", () => {
      this.reset();
      this.draw();
    });
    this.el.querySelectorAll("[data-crop-rotate]").forEach(button =>
      on(button, "click", () => this.rotate(Number(button.dataset.cropRotate))));
    on(this.zoom, "input", () => {
      this.scale = Number(this.zoom.value);
      this.draw();
    });
    on(this.canvas, "pointerdown", event => {
      if (!event.isPrimary || (event.pointerType === "mouse" && event.button !== 0)) return;
      this.canvas.focus({preventScroll: true});
      this.canvas.setPointerCapture(event.pointerId);
      this.drag = {x: event.clientX, y: event.clientY, id: event.pointerId};
    });
    on(this.canvas, "pointermove", event => {
      if (this.drag?.id !== event.pointerId) return;
      const factor = this.square() / this.canvas.getBoundingClientRect().width;
      this.x -= (event.clientX - this.drag.x) * factor;
      this.y -= (event.clientY - this.drag.y) * factor;
      this.drag.x = event.clientX;
      this.drag.y = event.clientY;
      this.draw();
    });
    for (const name of ["pointerup", "pointercancel", "lostpointercapture"]) {
      on(this.canvas, name, () => { this.drag = null; });
    }
    on(this.canvas, "keydown", event => {
      const delta = this.square() * (event.shiftKey ? 0.2 : 0.05);
      const offsets = {ArrowLeft: [delta, 0], ArrowRight: [-delta, 0], ArrowUp: [0, delta], ArrowDown: [0, -delta]};
      const move = offsets[event.key];
      if (!move) return;
      event.preventDefault();
      this.x += move[0];
      this.y += move[1];
      this.draw();
    });
    this.sync();
  },

  updated() { this.sync(); },
  destroyed() {
    this.controller.abort();
    this.bitmap?.close();
    clearTimeout(this.poll);
  },

  async request(event, payload) {
    const [result] = await this.pushEventTo(Number(this.el.dataset.target), "photo:" + event, payload);
    const reply = result?.value?.reply;
    if (!reply?.ok) throw new Error("photo request failed");
    return reply;
  },

  error(message) {
    const field = this.find("[data-photo-error]");
    field.textContent = message;
    field.hidden = !message;
  },

  status(message) {
    const field = this.find("[data-photo-status]");
    field.textContent = message;
    field.hidden = !message;
  },

  busy(on) {
    this.working = on;
    this.select.disabled = on;
    this.recrop.disabled = on || !this.el.dataset.active;
    this.discard.disabled = on;
    this.retry.disabled = on;
  },

  sync() {
    const {pending, active, photo} = this.el.dataset;
    const staged = !!this.draft.value;
    this.recrop.hidden = !active || staged;
    this.recrop.disabled = this.working || !active;
    this.discard.hidden = !staged;
    this.retry.hidden = pending !== "failed" || staged;
    if (!staged && !this.working) {
      this.status(pending === "failed" ? this.el.dataset.failed :
        pending === "pending" ? this.el.dataset.processing : "");
      const avatar = this.find("[data-photo-current] .staff-avatar");
      let image = avatar.querySelector("img");
      if (photo) {
        if (!image) {
          image = document.createElement("img");
          image.alt = "";
          avatar.append(image);
        }
        if (image.getAttribute("src") !== photo) image.src = photo;
      } else {
        image?.remove();
      }
    }
    clearTimeout(this.poll);
    if (pending === "pending" && !this.controller.signal.aborted) {
      this.poll = setTimeout(() => this.request("status", {}).then(() => this.sync()).catch(() => this.sync()), 2000);
    }
  },

  async openCrop(blob, crop, opener, existing = false) {
    this.error("");
    try {
      const bitmap = await createImageBitmap(blob, {imageOrientation: "from-image"});
      if (!this.el.isConnected) {
        bitmap.close();
        return;
      }
      this.bitmap?.close();
      this.bitmap = bitmap;
      this.blob = blob;
      this.existing = existing;
      this.assetId = crop?.asset_id;
      this.opener = opener;
      this.reset();
      if (crop) {
        this.rotation = crop.rotation || 0;
        const {width, height} = this.dimensions();
        const square = Math.min(crop.width * width, crop.height * height);
        this.scale = clamp(Math.min(width, height) / square, 1, 5);
        this.x = (crop.x + crop.width / 2) * width;
        this.y = (crop.y + crop.height / 2) * height;
        this.zoom.value = this.scale;
      }
      this.draw();
      this.dialog.showModal();
      this.canvas.focus();
    } catch {
      this.error(this.el.dataset.invalid);
    }
  },

  closeCrop() {
    this.dialog.close();
    this.bitmap?.close();
    this.bitmap = null;
    this.blob = null;
    this.opener?.focus({preventScroll: true});
  },

  reset() {
    this.rotation = 0;
    this.scale = 1;
    this.x = this.bitmap.width / 2;
    this.y = this.bitmap.height / 2;
    this.zoom.value = 1;
  },

  dimensions() {
    const turned = this.rotation % 180 !== 0;
    return {
      width: turned ? this.bitmap.height : this.bitmap.width,
      height: turned ? this.bitmap.width : this.bitmap.height
    };
  },

  square() {
    const {width, height} = this.dimensions();
    return Math.min(width, height) / this.scale;
  },

  rotate(degrees) {
    const {width, height} = this.dimensions();
    [this.x, this.y] = degrees === 90 ? [height - this.y, this.x] : [this.y, width - this.x];
    this.rotation = (this.rotation + degrees + 360) % 360;
    this.draw();
  },

  draw() {
    const {width, height} = this.dimensions();
    const square = this.square();
    this.x = clamp(this.x, square / 2, width - square / 2);
    this.y = clamp(this.y, square / 2, height - square / 2);
    const ctx = this.canvas.getContext("2d");
    ctx.resetTransform();
    ctx.clearRect(0, 0, this.canvas.width, this.canvas.height);
    const factor = this.canvas.width / square;
    ctx.scale(factor, factor);
    ctx.translate(square / 2 - this.x, square / 2 - this.y);
    ctx.translate(width / 2, height / 2);
    ctx.rotate(this.rotation * Math.PI / 180);
    ctx.drawImage(this.bitmap, -this.bitmap.width / 2, -this.bitmap.height / 2);
  },

  crop() {
    const {width, height} = this.dimensions();
    const square = this.square();
    return {
      x: (this.x - square / 2) / width,
      y: (this.y - square / 2) / height,
      width: square / width,
      height: square / height,
      rotation: this.rotation
    };
  },

  async apply() {
    const crop = this.crop();
    const existing = this.existing;
    const blob = this.blob;
    const preview = this.canvas.toDataURL("image/webp", 0.8);
    this.closeCrop();
    this.busy(true);
    this.error("");
    try {
      if (existing) {
        await this.request("recrop", {crop: {...crop, asset_id: this.assetId}});
      } else {
        this.status(this.el.dataset.uploading);
        const {upload} = await this.request("start", {mime_type: blob.type, size: blob.size, crop});
        const response = await fetch(upload.url, {
          method: "PUT", headers: upload.headers, body: blob,
          credentials: "omit", signal: this.controller.signal
        });
        if (!response.ok) throw new Error("storage rejected upload");
        await this.request("confirm", {id: upload.id});
      }
      this.preview.src = preview;
      this.setDraft(String(Date.now()));
      this.status(this.el.dataset.staged);
    } catch {
      this.request("cancel-upload", {}).catch(() => {});
      this.error(this.el.dataset.error);
      this.status("");
    } finally {
      this.busy(false);
      this.sync();
      if (this.opener?.isConnected && !this.opener.hidden) this.opener.focus({preventScroll: true});
      else this.select.focus({preventScroll: true});
    }
  },

  setDraft(value) {
    this.draft.value = value;
    this.draft.dispatchEvent(new Event("input", {bubbles: true}));
    this.preview.hidden = !value;
    this.find("[data-photo-current]").hidden = !!value;
  }
};
