const csrf = document.querySelector("meta[name='csrf-token']")?.content;
if (csrf) {
  const commentDraft = {
    mounted() {
      this.restore = () => {
        const saved = sessionStorage.getItem(this.el.dataset.draft);
        if (!saved) return;

        let draft;
        try {
          draft = JSON.parse(saved);
        } catch {
          return;
        }

        this.el.elements.comment.value = draft.comment;
        this.el.elements.key.value = draft.key;
        this.el.elements.revision.value = draft.revision;
      };
      this.save = () => {
        sessionStorage.setItem(this.el.dataset.draft, JSON.stringify({
          comment: this.el.elements.comment.value,
          revision: this.el.elements.revision.value,
          key: this.el.elements.key.value
        }));
      };
      this.rebase = (event) => {
        if (event.target.closest("[data-rebase-comment]")) {
          this.rebasing = true;
          this.pushEvent("apply-to-current", {comment: this.el.elements.comment.value});
        }
      };
      this.el.addEventListener("click", this.rebase);
      this.el.addEventListener("input", this.save);
      this.el.addEventListener("submit", this.save);
      this.handleEvent("visit:saved", ({key, next_key, revision, comment}) => {
        const saved = sessionStorage.getItem(this.el.dataset.draft);
        if (saved && JSON.parse(saved).key === key) {
          this.el.elements.key.value = next_key;
          this.el.elements.revision.value = revision;
          sessionStorage.removeItem(this.el.dataset.draft);
          this.el.elements.comment.value = comment ?? "";
        }
      });
      this.handleEvent("visit:rebase", () => {
        this.rebasing = false;
        this.save();
      });
      this.restore();
    },
    updated() {
      if (!this.rebasing) this.restore();
    },
    reconnected() {
      this.restore();
    },
    destroyed() {
      this.el.removeEventListener("click", this.rebase);
      this.el.removeEventListener("input", this.save);
      this.el.removeEventListener("submit", this.save);
    }
  };

  const socket = new window.LiveView.LiveSocket("/work-live", window.Phoenix.Socket, {
    params: {_csrf_token: csrf},
    hooks: {CommentDraft: commentDraft}
  });
  socket.connect();
}
