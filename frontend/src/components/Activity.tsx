import { AlertCircle, Check, ChevronDown, ChevronUp, X } from "lucide-react";
import { useState } from "react";
import { api } from "../lib/api";
import { useLive } from "../lib/events";
import { bytes, count } from "../lib/format";
import { attempt } from "../lib/ui";
import { uploads, useUploads } from "../lib/uploads";
import { Button, IconButton, ProgressBar } from "./ui";

/** Floating panel with uploads and running file operations. */
export function Activity() {
  const items = useUploads((s) => s.items);
  const ops = Object.values(useLive((s) => s.ops));
  const [open, setOpen] = useState(true);
  if (!items.length && !ops.length) return null;
  const active = items.filter((u) => u.status === "waiting" || u.status === "uploading");
  const size = items.reduce((n, u) => n + u.file.size, 0);
  const sent = items.reduce((n, u) => n + u.sent, 0);
  // Failures first, then what's in progress; thousands of rows would only slow the page down.
  const order = { error: 0, conflict: 0, uploading: 1, waiting: 2, done: 3 };
  const shown = [...items].sort((a, b) => order[a.status] - order[b.status]).slice(0, 50);
  const verbs: Record<string, string> = { copy: "Copying", move: "Moving", delete: "Moving to the trash" };
  return (
    <section aria-label="Transfers" className="glass absolute right-4 bottom-40 z-20 w-84 max-w-[calc(100vw-2rem)] rounded-3xl lg:bottom-28">
      <div className="flex items-center gap-1 py-2.5 pr-2.5 pl-5 text-sm font-medium">
        <span className="flex-1 truncate">
          {active.length
            ? `Uploading ${count(active.length, "file")}`
            : ops.length
              ? `${verbs[ops[0].op] ?? ops[0].op}…`
              : "Uploads finished"}
        </span>
        <IconButton icon={open ? ChevronDown : ChevronUp} label={open ? "Collapse" : "Expand"} size={16} onClick={() => setOpen(!open)} />
        {items.length > 0 && (
          <IconButton icon={X} label={active.length ? "Cancel all uploads" : "Close"} size={16} onClick={uploads.cancelAll} />
        )}
      </div>
      {active.length > 0 && <ProgressBar value={size ? sent / size : null} className="mx-5 mb-4" />}
      {open && (
        <ul className="max-h-64 space-y-3 overflow-y-auto px-5 pb-5 text-[13px]">
          {ops.map((o) => (
            <li key={o.id} className="flex items-center gap-2">
              <span className="min-w-0 flex-1">
                <span className="block truncate">{o.name}</span>
                <span className="text-faint">
                  {verbs[o.op]}
                  {o.done_bytes > 0 && ` · ${bytes(o.done_bytes)}`}
                </span>
              </span>
              {o.op !== "delete" && (
                <IconButton icon={X} size={14} label="Cancel" onClick={() => void attempt(() => api.delete(`/fs/ops/${o.id}`))} />
              )}
            </li>
          ))}
          {shown.map((u) => (
            <li key={u.key}>
              <div className="flex items-center gap-2">
                <span className="min-w-0 flex-1 truncate" title={u.name}>
                  {u.name.split("/").pop()}
                </span>
                {u.status === "done" ? (
                  <Check className="size-4 text-accent" />
                ) : (
                  <span className="text-faint tabular-nums">
                    {u.status === "uploading" && u.file.size > 0 && `${Math.floor((u.sent / u.file.size) * 100)}%`}
                  </span>
                )}
                {u.status !== "done" && <IconButton icon={X} size={14} label={`Cancel ${u.name}`} onClick={() => uploads.remove(u.key)} />}
              </div>
              {(u.status === "error" || u.status === "conflict") && (
                <div className="mt-1 flex items-center gap-2 text-danger">
                  <AlertCircle className="size-3.5 shrink-0" />
                  <span className="flex-1">{u.message}</span>
                  <Button className="h-7 px-2 text-xs" onClick={() => uploads.retry(u.key, u.status === "conflict")}>
                    {u.status === "conflict" ? "Replace" : "Retry"}
                  </Button>
                </div>
              )}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}
