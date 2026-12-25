import React, { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  Attachment, AttachmentAction, AttachmentActions, AttachmentContent,
  AttachmentDescription, AttachmentMedia, AttachmentTitle,
} from "./shadcn/attachment";

const validTypes = ["image/jpeg", "image/png", "image/webp"];
const maxSize = 512000;

function metadata(url, unit) {
  const offset = url.indexOf(",");
  const encoded = url.slice(offset + 1);
  const bytes = Math.floor(encoded.length * .75) - (encoded.match(/=*$/)[0].length);
  return url.slice(6, url.indexOf(";")).split("/").pop().toUpperCase() +
    " " + Math.ceil(bytes / 1024) + " " + unit;
}

function Thumbnail({src}) {
  if (src) return <img alt="" src={src} />;
  return <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.5" aria-hidden="true">
    <rect x="3" y="3" width="18" height="18" rx="3"/><circle cx="8.5" cy="8" r="1.4"/>
    <path d="m3.5 17 5-5 3.5 3 3.5-4 5 5"/>
  </svg>;
}

function PhotoAttachment({input, labels, frame}) {
  const [src, setSrc] = useState(input.value);
  const [name, setName] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [over, setOver] = useState(false);
  const picker = useRef(null);
  const choose = useRef(null);
  const reader = useRef(null);

  useEffect(() => {
    const form = input.form;
    const waitForRead = event => {
      if (reader.current) { event.preventDefault(); event.stopImmediatePropagation(); }
    };
    form.addEventListener("submit", waitForRead, true);
    return () => {
      form.removeEventListener("submit", waitForRead, true);
      reader.current?.abort();
      reader.current = null;
    };
  }, [input]);

  function update(value) {
    input.value = value;
    input.dispatchEvent(new Event("input", {bubbles: true}));
    setSrc(value);
  }

  function cancelRead() {
    reader.current?.abort();
    reader.current = null;
    setBusy(false);
  }

  function readFile(file) {
    if (!file) return;
    cancelRead();
    setError("");
    if (!validTypes.includes(file.type) || file.size > (frame ? 10_000_000 : maxSize) || file.size === 0) {
      setError(labels.invalid);
      return;
    }
    const active = new FileReader();
    reader.current = active;
    setBusy(true);
    active.onload = async () => {
      const image = new Image();
      image.src = active.result;
      try {
        await image.decode();
        if (reader.current !== active) return;
        const result = frame ? await frame(file, choose.current) : active.result;
        if (reader.current !== active || !result) return;
        setName(file.name);
        update(result);
      } catch {
        if (reader.current === active) setError(labels.invalid);
      } finally {
        if (reader.current === active) { reader.current = null; setBusy(false); }
      }
    };
    active.onerror = () => {
      if (reader.current !== active) return;
      reader.current = null;
      setBusy(false);
      setError(labels.invalid);
    };
    active.readAsDataURL(file);
  }

  function remove() {
    cancelRead();
    setName("");
    setError("");
    update("");
    choose.current?.focus();
  }

  return <>
    <input ref={picker} type="file" accept={validTypes.join(",")} hidden onChange={event => {
      const file = event.target.files[0];
      event.target.value = "";
      readFile(file);
    }}/>
    <Attachment className="service-attachment" state={error ? "error" : busy ? "processing" : src ? "done" : "idle"}
      data-dragging={over || undefined} aria-busy={busy}
      onDragOver={event => { if (event.dataTransfer.types.includes("Files")) { event.preventDefault(); setOver(true); } }}
      onDragLeave={event => { if (!event.currentTarget.contains(event.relatedTarget)) setOver(false); }}
      onDrop={event => { event.preventDefault(); setOver(false); readFile(event.dataTransfer.files[0]); }}>
      <AttachmentMedia variant={src ? "image" : "icon"}><Thumbnail src={src}/></AttachmentMedia>
      <AttachmentContent>
        <AttachmentTitle>{src ? name || labels.saved : labels.drop}</AttachmentTitle>
        <AttachmentDescription aria-live="polite">
          {error || (busy ? labels.reading : src ? metadata(src, labels.kib) : labels.formats)}
        </AttachmentDescription>
      </AttachmentContent>
      <AttachmentActions>
        <AttachmentAction ref={choose} type="button" className="work-button work-outline" size="sm"
          onClick={() => picker.current.click()}>{src ? labels.replace : labels.choose}</AttachmentAction>
        {src && <AttachmentAction type="button" className="work-button work-outline service-attachment-remove" aria-label={labels.remove} title={labels.remove} onClick={remove}>
          <svg width="16" height="16" aria-hidden="true"><use href="/work-assets/vendor/lucide.svg#x"/></svg>
        </AttachmentAction>}
      </AttachmentActions>
    </Attachment>
  </>;
}

export function mountServicePhoto(container, frame) {
  const root = createRoot(container.querySelector("[data-surface]"));
  root.render(<PhotoAttachment input={container.querySelector('input[type=hidden]')} labels={container.dataset} frame={frame}/>);
  return () => root.unmount();
}
