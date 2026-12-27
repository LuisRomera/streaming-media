import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { api, ApiError, queryClient, qs } from "../lib/api";
import { attempt, confirm, toast } from "../lib/ui";
import { Button, Failure, inputClass, Modal, Spinner } from "./ui";

/** What is edited: a file, or something that may have several. */
export type Editable = { what: "file" | "title" | "episode" | "album"; id: number } | { path: string };

interface Field {
  key: string;
  label: string;
  kind: "text" | "multiline" | "number" | "date" | "moment" | "place";
  value: string | null;
  required: boolean;
}

interface Form {
  what: "file" | "title" | "episode" | "album";
  id: number;
  heading: string;
  fields: Field[];
  files: { id: number; name: string; ext: string; can_rename: boolean }[];
  /** Whether they can also be kept inside the file. */
  can_write: boolean;
  edited: boolean;
  warning?: string | null;
}

/** The form that the server describes, for the details of anything and the names of its files. */
export function DetailsEditor({ of, onClose }: { of: Editable; onClose: (saved: boolean) => void }) {
  const url = "path" in of ? `/metadata${qs({ path: of.path })}` : `/metadata/${of.what}/${of.id}`;
  const { data, error } = useQuery({ queryKey: ["metadata", url], queryFn: () => api.get<Form>(url), gcTime: 0, staleTime: Infinity });
  if (data) return <Fields form={data} onClose={onClose} />;
  const missing = error instanceof ApiError && error.status === 404;
  return (
    <Modal title="Edit details" onClose={() => onClose(false)}>
      {error ? <Failure error={missing ? new Error("It is no longer in the library.") : error} /> : <Spinner className="py-10" />}
    </Modal>
  );
}

function Fields({ form, onClose }: { form: Form; onClose: (saved: boolean) => void }) {
  const [values, setValues] = useState<Record<string, string>>({});
  const [names, setNames] = useState<Record<number, string>>({});
  const [write, setWrite] = useState(false);
  const [busy, setBusy] = useState(false);
  const now = (f: Field) => values[f.key] ?? f.value ?? "";
  const changes = Object.fromEntries(
    form.fields.filter((f) => now(f).trim() !== (f.value ?? "")).map((f) => [f.key, now(f).trim() || null]),
  );
  const renames = Object.fromEntries(
    form.files.filter((f) => names[f.id] !== undefined && names[f.id]!.trim() !== f.name).map((f) => [f.id, names[f.id]!.trim()]),
  );
  const changed = Object.keys(changes).length > 0 || Object.keys(renames).length > 0;
  const valid = form.fields.every((f) => !f.required || now(f).trim() !== "" || !f.value) && Object.values(renames).every(Boolean);

  const send = async (action: () => Promise<Form>, message: string) => {
    setBusy(true);
    let warning: string | null | undefined;
    const ok = await attempt(async () => {
      ({ warning } = await action());
    });
    setBusy(false);
    if (!ok) return;
    void queryClient.invalidateQueries({ predicate: (q) => q.queryKey[0] !== "metadata" });
    if (warning) toast(warning, true);
    else toast(message);
    onClose(true);
  };
  const url = `/metadata/${form.what}/${form.id}`;
  const save = () => send(() => api.patch<Form>(url, { changes, names: renames, write: write && form.can_write }), "Saved");
  const undo = async () => {
    const yes = await confirm({
      title: "Go back to the file's own details?",
      body: "What was changed here by hand is forgotten. The name of the file stays the same.",
      action: "Go back",
    });
    if (yes) await send(() => api.delete<Form>(url), "Details of the file restored");
  };

  const input = (f: Field) => {
    const shared = {
      className: inputClass,
      value: now(f),
      onChange: (e: { target: { value: string } }) => setValues({ ...values, [f.key]: e.target.value }),
    };
    if (f.kind === "multiline") return <textarea rows={4} {...shared} />;
    if (f.kind === "moment") return <input type="datetime-local" step={1} min="1800-01-01T00:00" max="9999-12-31T23:59" {...shared} />;
    if (f.kind === "date") return <input type="date" min="1800-01-01" max="9999-12-31" {...shared} />;
    return <input inputMode={f.kind === "number" ? "decimal" : undefined} placeholder={f.kind === "place" ? "For example 41.385, 2.173" : undefined} {...shared} />;
  };
  return (
    <Modal
      title={`Edit ${form.heading.toLowerCase()}`}
      onClose={() => !busy && onClose(false)}
      footer={
        <>
          <Button variant="ghost" disabled={busy} onClick={() => onClose(false)}>
            Cancel
          </Button>
          <Button variant="primary" busy={busy} disabled={!changed || !valid} onClick={() => void save()}>
            Save
          </Button>
        </>
      }
    >
      <div className="grid grid-cols-2 gap-4">
        {form.fields.map((f) => (
          <label key={f.key} className={f.kind === "number" ? "block text-sm" : "col-span-2 block text-sm"}>
            <span className="mb-1.5 block text-soft">{f.label}</span>
            {input(f)}
          </label>
        ))}
        {form.files.map((f) => (
          <label key={f.id} className="col-span-2 block text-sm">
            <span className="mb-1.5 block text-soft">File name</span>
            <span className="flex items-center gap-2">
              <input
                className={`${inputClass} disabled:opacity-50`}
                disabled={!f.can_rename}
                value={names[f.id] ?? f.name}
                onChange={(e) => setNames({ ...names, [f.id]: e.target.value })}
              />
              <span className="shrink-0 text-faint">{f.ext}</span>
            </span>
            {!f.can_rename && <span className="mt-1 block text-xs text-faint">The server can't change this folder: it is read-only.</span>}
          </label>
        ))}
      </div>
      {form.what === "file" ? (
        <label className="mt-6 flex items-start gap-2.5 border-t border-line pt-4 text-sm">
          <input type="checkbox" checked={write && form.can_write} disabled={!form.can_write} onChange={(e) => setWrite(e.target.checked)} className="mt-1 accent-accent" />
          <span>
            Also write the changes into the file
            <span className="block text-xs text-faint">
              {form.can_write
                ? "Other programs will see them too. The picture or the sound stay the same."
                : "This file can't be changed by the server, so they are only kept here."}
            </span>
          </span>
        </label>
      ) : (
        <p className="mt-5 text-xs text-faint">What you edit isn't changed by automatic updates.</p>
      )}
      {form.edited && (
        <button type="button" disabled={busy} onClick={() => void undo()} className="mt-4 text-sm text-accent hover:underline">
          Go back to the file's own details
        </button>
      )}
    </Modal>
  );
}
