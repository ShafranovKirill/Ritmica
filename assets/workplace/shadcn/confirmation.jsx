// Base UI AlertDialog composition used by the Delivest shadcn/ui staff panels.
import React, {useRef} from "react";
import {createRoot} from "react-dom/client";
import {AlertDialog} from "@base-ui/react/alert-dialog";
import {Button} from "./button";

function Confirmation({title, description, rows, cancel, action, finish, container}) {
  const initialFocus = useRef(null);
  return <AlertDialog.Root open onOpenChange={open => { if (!open) finish(false); }}>
    <AlertDialog.Portal container={container}>
      <AlertDialog.Backdrop className="work-alert-overlay" />
      <AlertDialog.Popup className="work-alert-popup" initialFocus={initialFocus} finalFocus={false}>
        <AlertDialog.Title>{title}</AlertDialog.Title>
        {description && <AlertDialog.Description>{description}</AlertDialog.Description>}
        {rows?.length > 0 && <dl>{rows.map(([label,value]) =>
          <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>}
        <footer className="work-alert-actions">
          <Button ref={initialFocus} variant="outline" className="work-button work-outline" onClick={() => finish(false)}>{cancel}</Button>
          <Button className="work-button work-primary" onClick={() => finish(true)}>{action}</Button>
        </footer>
      </AlertDialog.Popup>
    </AlertDialog.Portal>
  </AlertDialog.Root>;
}

export function showConfirmation(options) {
  const host = document.createElement("div");
  const opener = document.activeElement;
  // Keep the portal in the top layer when the action came from a modal or open listbox.
  (opener?.closest("dialog:modal, :popover-open") || document.body).append(host);
  const root = createRoot(host);
  return new Promise(resolve => {
    let finished = false;
    function finish(approved) {
      if (finished) return;
      finished = true;
      options.signal?.removeEventListener("abort", abort);
      root.unmount();
      host.remove();
      if (opener?.isConnected) opener.focus({preventScroll:true});
      resolve(approved);
    }
    const abort = () => finish(false);
    if (options.signal?.aborted) return abort();
    options.signal?.addEventListener("abort", abort, {once:true});
    root.render(<Confirmation {...options} container={host} finish={finish} />);
  });
}
