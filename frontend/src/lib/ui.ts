import { create } from "zustand";
import { errorText } from "./api";

export interface Toast {
  id: number;
  text: string;
  error: boolean;
}

export interface DialogRequest {
  title: string;
  body?: string;
  action: string;
  danger?: boolean;
  /** Present for prompts. */
  input?: { label: string; value: string };
  resolve: (value: string | null) => void;
}

interface Ui {
  toasts: Toast[];
  dialog: DialogRequest | null;
}

export const useUi = create<Ui>(() => ({ toasts: [], dialog: null }));

let nextId = 1;
export function toast(text: string, error = false) {
  const id = nextId++;
  useUi.setState((s) => ({ toasts: [...s.toasts.slice(-3), { id, text, error }] }));
  setTimeout(() => dismiss(id), error ? 7000 : 3500);
}
export const dismiss = (id: number) => useUi.setState((s) => ({ toasts: s.toasts.filter((t) => t.id !== id) }));
export const toastError = (e: unknown) => toast(errorText(e), true);

/** Runs an action, reporting failures. Resolves to whether it succeeded. */
export async function attempt(action: () => Promise<unknown>, success?: string): Promise<boolean> {
  try {
    await action();
    if (success) toast(success);
    return true;
  } catch (e) {
    toastError(e);
    return false;
  }
}

const open = (d: Omit<DialogRequest, "resolve">) =>
  new Promise<string | null>((resolve) => {
    useUi.getState().dialog?.resolve(null);
    useUi.setState({ dialog: { ...d, resolve } });
  });

export const confirm = async (d: { title: string; body?: string; action: string; danger?: boolean }) =>
  (await open(d)) !== null;

export const prompt = (d: { title: string; label: string; value?: string; action: string }) =>
  open({ title: d.title, action: d.action, input: { label: d.label, value: d.value ?? "" } });
