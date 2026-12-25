const clamp = (n, low, high) => Math.max(low, Math.min(high, n));

// Keep the full EXIF-oriented photo fixed. Only the fixed-ratio selection can move
// or resize. The canvas fits the image's aspect ratio and is sized by the modal.
const template = `
  <cropper-canvas>
    <cropper-image style="left:0;top:0" initial-fit="contain"></cropper-image>
    <cropper-shade theme-color="var(--photo-crop-shade)" hidden></cropper-shade>
    <cropper-selection aspect-ratio="1" movable resizable precise outlined theme-color="var(--photo-crop-line)">
      <cropper-grid covered theme-color="var(--photo-crop-grid)"></cropper-grid>
      <cropper-handle action="move" plain></cropper-handle>
      <cropper-handle action="nw-resize" theme-color="transparent"></cropper-handle>
      <cropper-handle action="ne-resize" theme-color="transparent"></cropper-handle>
      <cropper-handle action="sw-resize" theme-color="transparent"></cropper-handle>
      <cropper-handle action="se-resize" theme-color="transparent"></cropper-handle>
      <span class="staff-crop-corner staff-crop-corner-nw" aria-hidden="true"></span>
      <span class="staff-crop-corner staff-crop-corner-ne" aria-hidden="true"></span>
      <span class="staff-crop-corner staff-crop-corner-sw" aria-hidden="true"></span>
      <span class="staff-crop-corner staff-crop-corner-se" aria-hidden="true"></span>
    </cropper-selection>
  </cropper-canvas>`;

// Older assets may have been manually rotated. Restore the selected part of the
// source image in its EXIF orientation when opening the new crop editor.
function originalFrame(crop) {
  if (!crop) return null;
  const {x, y, width, height, rotation} = crop;
  switch (rotation) {
    case 90: return {x: y, y: 1 - x - width, width: height, height: width};
    case 180: return {x: 1 - x - width, y: 1 - y - height, width, height};
    case 270: return {x: 1 - y - height, y: x, width: height, height: width};
    default: return {x, y, width, height};
  }
}

export const photoUpload = {
  mounted() {
    this.find = selector => this.el.querySelector(selector);
    this.stage = this.find("[data-crop-stage]");
    this.dialog = this.find("[data-photo-crop]");
    this.preview = this.find("[data-photo-preview]");
    this.fileInput = this.find("[data-photo-file]");
    this.select = this.find("[data-photo-select]");
    this.recrop = this.find("[data-photo-recrop]");
    this.discard = this.find("[data-photo-discard]");
    this.retry = this.find("[data-photo-retry]");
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
    this.sync();
  },

  updated() { this.sync(); },
  destroyed() {
    this.controller.abort();
    this.releaseCrop();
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
      this.releaseCrop();
      this.objectUrl = URL.createObjectURL(blob);
      const source = new Image();
      source.src = this.objectUrl;
      source.alt = this.stage.dataset.label;
      source.hidden = true;
      const [{default: Cropper}] = await Promise.all([
        import("../vendor/cropper.js"),
        source.decode()
      ]);
      if (!this.el.isConnected) {
        this.releaseCrop();
        return;
      }

      this.source = source;
      this.blob = blob;
      this.existing = existing;
      this.assetId = crop?.asset_id;
      this.opener = opener;
      this.frame = originalFrame(crop);

      this.stage.style.setProperty("--photo-ratio", source.naturalWidth / source.naturalHeight);
      this.stage.append(source);
      this.dialog.showModal();
      this.ratio = Number(this.dialog.dataset.ratio) || 1;
      this.cropper = new Cropper(source, {container: this.stage, template: template.replace('aspect-ratio="1"', 'aspect-ratio="' + this.ratio + '"')});
      this.cropCanvas = this.cropper.getCropperCanvas();
      this.cropImage = this.cropper.getCropperImage();
      this.selection = this.cropper.getCropperSelection();
      this.selection.tabIndex = 0;
      this.selection.setAttribute("role", "group");
      this.selection.setAttribute("aria-label", this.stage.dataset.label);
      this.selection.setAttribute("aria-describedby", this.stage.dataset.hint);
      this.selection.setAttribute("aria-keyshortcuts", "ArrowUp ArrowDown ArrowLeft ArrowRight + -");
      this.selection.addEventListener("change", event => this.selectionChanged(event));
      this.selection.addEventListener("keydown", event => this.adjustFrame(event));
      this.selection.addEventListener("pointerdown", () => this.selection.focus({preventScroll: true}));

      await this.cropImage.$ready();
      if (!this.selection || !this.el.isConnected) return;
      this.layoutCrop();
      this.cropResize = new ResizeObserver(() => this.layoutCrop());
      this.cropResize.observe(this.stage);
      this.selection.focus({preventScroll: true});
    } catch {
      this.closeCrop();
      this.error(this.el.dataset.invalid);
    }
  },

  releaseCrop() {
    this.cropResize?.disconnect();
    this.cropResize = null;
    this.cropper?.destroy();
    this.cropper = null;
    this.cropCanvas = null;
    this.cropImage = null;
    this.selection = null;
    this.source = null;
    this.bounds = null;
    this.frame = null;
    this.blob = null;
    this.stage?.replaceChildren();
    if (this.objectUrl) URL.revokeObjectURL(this.objectUrl);
    this.objectUrl = null;
  },

  closeCrop() {
    if (this.dialog.open) this.dialog.close();
    this.releaseCrop();
    this.opener?.focus({preventScroll: true});
  },

  layoutCrop() {
    if (!this.cropCanvas || !this.dialog.open) return;
    const {naturalWidth, naturalHeight} = this.source;
    const {width: canvasWidth, height: canvasHeight} = this.cropCanvas.getBoundingClientRect();
    if (!canvasWidth || !canvasHeight) return;

    const scale = Math.min(canvasWidth / naturalWidth, canvasHeight / naturalHeight);
    const width = naturalWidth * scale;
    const height = naturalHeight * scale;
    const x = (canvasWidth - width) / 2;
    const y = (canvasHeight - height) / 2;

    // Cropper-image transforms from its center. Temporarily enable programmatic
    // scaling when the modal is resized, then disable image gestures again.
    this.cropImage.scalable = true;
    this.cropImage.translatable = true;
    this.cropImage.$setTransform(scale, 0, 0, scale,
      (canvasWidth - naturalWidth) / 2, (canvasHeight - naturalHeight) / 2);
    this.cropImage.scalable = false;
    this.cropImage.translatable = false;

    this.bounds = {x, y, width, height, scale};
    this.selection.minInset = `${y}px ${x}px ${y}px ${x}px`;

    const previous = this.frame;
    const side = previous ?
      Math.min(previous.width * width, previous.height * height * this.ratio) :
      Math.min(width, height * this.ratio) * (this.gallery ? 1 : 0.8);
    this.minSide = Math.min(20, side);
    const left = previous ? x + previous.x * width : x + (width - side) / 2;
    const top = previous ? y + previous.y * height : y + (height - side / this.ratio) / 2;
    this.setFrame(left, top, side);
  },

  setFrame(x, y, side) {
    const bounds = this.bounds;
    side = clamp(side, this.minSide, Math.min(bounds.width, bounds.height * this.ratio));
    x = clamp(x, bounds.x, bounds.x + bounds.width - side);
    y = clamp(y, bounds.y, bounds.y + bounds.height - side / this.ratio);
    this.selection.$change(x, y, side, side / this.ratio);
  },

  selectionChanged(event) {
    if (!this.bounds) return;
    const {x, y, width, height} = event.detail;
    const bounds = this.bounds;
    const tolerance = 0.01;
    if (width < this.minSide - tolerance || Math.abs(width - height * this.ratio) > tolerance ||
        x < bounds.x - tolerance || y < bounds.y - tolerance ||
        x + width > bounds.x + bounds.width + tolerance ||
        y + height > bounds.y + bounds.height + tolerance) {
      event.preventDefault();
      return;
    }

    // Use one physical pixel size for both axes so the server always receives
    // the same aspect ratio even for very large photographs.
    const {naturalWidth, naturalHeight} = this.source;
    const side = Math.min(width / bounds.scale, naturalWidth, naturalHeight * this.ratio);
    const warning = this.dialog.querySelector("[data-crop-warning]");
    if (warning) warning.hidden = side >= 1900;
    this.frame = {
      x: clamp((x - bounds.x) / bounds.scale, 0, naturalWidth - side) / naturalWidth,
      y: clamp((y - bounds.y) / bounds.scale, 0, naturalHeight - side / this.ratio) / naturalHeight,
      width: side / naturalWidth,
      height: side / this.ratio / naturalHeight,
      rotation: 0
    };
  },

  adjustFrame(event) {
    if (!this.bounds) return;
    const step = event.shiftKey ? 10 : 2;
    const {x, y, width} = this.selection;
    const movement = {ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step]};
    if (movement[event.key]) {
      event.preventDefault();
      this.setFrame(x + movement[event.key][0], y + movement[event.key][1], width);
    } else if (["+", "=", "-", "_"].includes(event.key)) {
      event.preventDefault();
      const bounds = this.bounds;
      const side = clamp(width * (["+", "="].includes(event.key) ? 1.1 : 0.9),
        this.minSide, Math.min(bounds.width, bounds.height * this.ratio));
      this.setFrame(x + (width - side) / 2, y + (width - side) / (2 * this.ratio), side);
    }
  },

  async apply() {
    if (this.working || !this.frame || !this.selection) return;
    const crop = {...this.frame};
    const existing = this.existing;
    const blob = this.blob;
    const assetId = this.assetId;
    this.busy(true);
    this.error("");
    const apply = this.find("[data-crop-apply]");
    apply.disabled = true;
    try {
      const canvas = await this.selection.$toCanvas({width: 640, height: 640});
      const preview = canvas.toDataURL("image/webp", 0.8);
      this.closeCrop();
      if (existing) {
        await this.request("recrop", {crop: {...crop, asset_id: assetId}});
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
      this.closeCrop();
      this.request("cancel-upload", {}).catch(() => {});
      this.error(this.el.dataset.error);
      this.status("");
    } finally {
      apply.disabled = false;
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

function fitImage(source, size) {
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = size;
  const scale = size / Math.max(source.naturalWidth, source.naturalHeight);
  const width = Math.max(1, Math.round(source.naturalWidth * scale));
  const height = Math.max(1, Math.round(source.naturalHeight * scale));
  canvas.getContext("2d").drawImage(source, (size - width) / 2, (size - height) / 2, width, height);
  return canvas;
}

// Reuse the staff dialog, gestures, keyboard and orientation for gallery and avatar edits.
export function chooseFrame(el, blob, previous, opener, previewSize) {
  return new Promise(resolve => {
    const dialog = el.querySelector("[data-photo-crop]");
    const controller = new AbortController();
    const editor = Object.assign(Object.create(photoUpload), {
      el, dialog, gallery: true, stage: dialog.querySelector("[data-crop-stage]"),
      error(message) { el.querySelector("[data-gallery-error]").textContent = message; },
      closeCrop(frame) {
        controller.abort();
        photoUpload.closeCrop.call(this);
        resolve(frame);
      }
    });
    const on = (target, event, fn) => target.addEventListener(event, fn, {signal: controller.signal});
    on(dialog, "cancel", e => { e.preventDefault(); editor.closeCrop(); });
    on(dialog, "close", () => editor.closeCrop());
    dialog.querySelectorAll("[data-crop-close]").forEach(b => on(b, "click", () => editor.closeCrop()));
    const apply = dialog.querySelector("[data-crop-apply]");
    const fit = dialog.querySelector("[data-crop-fit]");
    const finish = async useEntireImage => {
      if (!editor.frame || apply.disabled) return;
      if (!previewSize) {
        editor.closeCrop({...editor.frame});
        return;
      }
      apply.disabled = true;
      if (fit) fit.disabled = true;
      try {
        const canvas = useEntireImage
          ? fitImage(editor.source, previewSize)
          : await editor.selection.$toCanvas({width: previewSize, height: previewSize});
        if (!controller.signal.aborted) editor.closeCrop(canvas.toDataURL("image/webp", 0.8));
      } catch {
        editor.closeCrop();
        editor.error(el.dataset.invalid);
      } finally {
        apply.disabled = false;
        if (fit) fit.disabled = false;
      }
    };
    on(apply, "click", () => finish(false));
    if (fit) on(fit, "click", () => finish(true));
    editor.openCrop(blob, previous, opener);
  });
}
