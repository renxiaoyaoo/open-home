"use client";

import { useEffect, useRef } from "react";

const FOCUSABLE =
  'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

// Layer arbitration for stacked dialogs: every active dialog registers a
// layer here in mount order, and only the topmost layer handles Escape/Tab,
// so one Escape closes just the top dialog instead of every mounted dialog.
const modalStack: object[] = [];

/**
 * Focus management for the custom aria-modal dialogs: moves focus into the
 * dialog on open (first focusable element, falling back to the dialog itself),
 * traps Tab/Shift+Tab inside it, closes on Escape, and restores focus to the
 * element that opened it. Attach the returned ref to the dialog element and
 * give that element tabIndex={-1}.
 */
export function useModalDialog(onClose: () => void, active = true) {
  const dialogRef = useRef<HTMLElement | null>(null);
  const onCloseRef = useRef(onClose);
  useEffect(() => { onCloseRef.current = onClose; });

  useEffect(() => {
    if (!active) return;
    const dialog = dialogRef.current;
    if (!dialog) return;
    const previouslyFocused =
      document.activeElement instanceof HTMLElement ? document.activeElement : null;
    const focusable = () =>
      Array.from(dialog.querySelectorAll<HTMLElement>(FOCUSABLE)).filter(
        (element) => element.getClientRects().length > 0,
      );
    const layer = {};
    modalStack.push(layer);
    (focusable()[0] ?? dialog).focus();

    const onKeyDown = (event: KeyboardEvent) => {
      if (modalStack[modalStack.length - 1] !== layer) return;
      if (event.key === "Escape") {
        event.preventDefault();
        onCloseRef.current();
        return;
      }
      if (event.key !== "Tab") return;
      const items = focusable();
      if (!items.length) {
        event.preventDefault();
        dialog.focus();
        return;
      }
      const first = items[0];
      const last = items[items.length - 1];
      if (event.shiftKey && (document.activeElement === first || document.activeElement === dialog)) {
        event.preventDefault();
        last.focus();
      } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first.focus();
      } else if (!dialog.contains(document.activeElement)) {
        event.preventDefault();
        first.focus();
      }
    };
    document.addEventListener("keydown", onKeyDown, true);
    return () => {
      document.removeEventListener("keydown", onKeyDown, true);
      const wasTop = modalStack[modalStack.length - 1] === layer;
      const index = modalStack.indexOf(layer);
      if (index !== -1) modalStack.splice(index, 1);
      if (wasTop && previouslyFocused?.isConnected) previouslyFocused.focus();
    };
  }, [active]);

  return dialogRef;
}
