const drafts = new Map();

export function clearDrafts() {
  drafts.clear();
  try {
    for (const key of Object.keys(sessionStorage)) {
      if (key.startsWith("ritmica/work/")) sessionStorage.removeItem(key);
    }
  } catch {
    // Some browsers block sessionStorage.
  }
}

function readDraft(key) {
  try {
    return drafts.get(key) ?? JSON.parse(sessionStorage.getItem(key));
  } catch {
    return drafts.get(key);
  }
}

export function writeDraft(key, record) {
  if (record) drafts.set(key, record);
  else drafts.delete(key);

  try {
    if (record) sessionStorage.setItem(key, JSON.stringify(record));
    else sessionStorage.removeItem(key);
  } catch {
    // A blocked storage API still allows recovery while this page is open.
  }
}

// The last input may still be debounced, or the visit may have closed while offline.
export const closedCommentDraft = {
  mounted() {
    this.updated();
  },

  updated() {
    const record = readDraft(this.el.dataset.draft);
    if (!record) return;
    this.el.hidden = record.comment === this.el.dataset.savedComment;
    this.el.toggleAttribute("data-dirty", !this.el.hidden);
    this.el.querySelector("[data-closed-draft]").textContent = record.comment;
  }
};

export const commentDraft = {
  mounted() {
    this.storageKey = this.el.dataset.draft;
    this.record = readDraft(this.storageKey);
    this.offline = false;
    this.submitting = false;
    this.captureDraft = () => {
      const {comment, revision, key} = this.el.elements;
      const saved = this.record?.saved ?? this.el.dataset.savedComment;
      this.setRecord(comment.value === saved ? null : {
        comment: comment.value, revision: revision.value, key: key.value, saved, pending: false
      });
      this.sync();
    };
    this.submitDraft = (event) => {
      if (this.offline || !navigator.onLine || this.record?.pending || this.conflicted()) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }
      const {comment, revision, key} = this.el.elements;
      this.setRecord({
        comment: comment.value, revision: revision.value, key: key.value,
        saved: this.record?.saved ?? this.el.dataset.savedComment, pending: true
      });
      this.submitting = true;
      // LiveView serializes the form in its submit listener.
      queueMicrotask(() => this.sync());
    };
    this.rebase = (event) => {
      if (event.target.closest("[data-rebase-comment]") && !this.record?.pending) {
        this.pushEventTo(this.el, "apply-to-current", {
          comment: this.el.elements.comment.value, revision: this.el.dataset.currentRevision
        });
      }
    };
    this.discard = () => {
      this.submitting = false;
      this.setRecord(null);
      this.el.elements.comment.value = this.el.dataset.savedComment;
      this.sync();
    };
    this.el.addEventListener("work:discard", this.discard);
    this.networkChanged = () => this.sync();
    window.addEventListener("online", this.networkChanged);
    window.addEventListener("offline", this.networkChanged);
    this.el.addEventListener("input", this.captureDraft);
    this.el.addEventListener("submit", this.submitDraft, true);
    this.el.addEventListener("click", this.rebase);

    this.handleEvent("visit:saved", ({key, next_key, revision, comment}) => {
      if (this.record?.key !== key) return;
      this.submitting = false;
      this.setRecord(null);
      this.el.elements.key.value = next_key;
      this.el.elements.revision.value = revision;
      this.el.elements.comment.value = comment ?? "";
      this.sync();
    });
    this.handleEvent("visit:rejected", ({key}) => {
      if (this.record?.key !== key) return;
      this.submitting = false;
      this.setRecord({...this.record, pending: false});
      this.sync();
    });
    this.handleEvent("visit:rebase", ({key, revision, saved}) => {
      const comment = this.el.elements.comment.value;
      this.setRecord(comment === saved ? null : {key, revision, comment, saved, pending: false});
      this.sync();
    });
    this.sync();
    this.recoverSubmission();
  },

  updated() {
    this.sync();
  },

  disconnected() {
    this.offline = true;
    this.submitting = false;
    this.sync();
  },

  reconnected() {
    this.offline = false;
    this.sync();
    this.recoverSubmission();
  },

  destroyed() {
    this.el.removeEventListener("work:discard", this.discard);
    window.removeEventListener("online", this.networkChanged);
    window.removeEventListener("offline", this.networkChanged);
    this.el.removeEventListener("input", this.captureDraft);
    this.el.removeEventListener("submit", this.submitDraft, true);
    this.el.removeEventListener("click", this.rebase);
  },

  setRecord(value) {
    this.record = value;
    writeDraft(this.storageKey, value);
    this.el.toggleAttribute("data-dirty", Boolean(value));
  },

  conflicted() {
    const revision = this.record?.revision ?? this.el.dataset.serverRevision;
    return String(revision) !== this.el.dataset.currentRevision;
  },

  sync() {
    const {comment, revision, key} = this.el.elements;
    if (this.record) {
      if (comment.value !== this.record.comment) comment.value = this.record.comment;
      revision.value = this.record.revision;
      key.value = this.record.key;
    }
    this.el.toggleAttribute("data-dirty", Boolean(this.record));
    comment.readOnly = Boolean(this.record?.pending);
    this.el.querySelector("[data-comment-conflict]").hidden = !this.conflicted() || Boolean(this.record?.pending);
    this.el.querySelector("[data-pending-save]").hidden = !this.record?.pending;
    const submit = this.el.closest("dialog").querySelector("[data-save-comment]");
    if (submit) {
      const unavailable = this.offline || !navigator.onLine || this.record?.pending || this.conflicted();
      submit.setAttribute("aria-disabled", String(Boolean(unavailable)));
      submit.toggleAttribute("data-comment-saving", Boolean(this.record?.pending));
    }
  },

  recoverSubmission() {
    if (!this.record?.pending || this.submitting) return;
    this.submitting = true;
    const {comment, revision, key} = this.record;
    this.pushEventTo(this.el, "save-comment", {comment, revision: String(revision), key});
  }
};
