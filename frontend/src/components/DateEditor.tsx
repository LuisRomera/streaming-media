import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { api, queryClient } from "../lib/api";
import { count } from "../lib/format";
import { attempt, toast } from "../lib/ui";
import { Button, inputClass, Modal, ProgressBar } from "./ui";

type Source = "date" | "name" | "file";

interface Result {
  changed: number;
  skipped: number;
  written: number;
  failed: { name: string; error: string }[];
}

/** Small requests, so that writing many files shows progress. */
const BATCH = 100;

export function DateEditor({ ids, date: initial, onClose }: { ids: number[]; date?: string | null; onClose: (saved: boolean) => void }) {
  const one = ids.length === 1;
  const [source, setSource] = useState<Source>("date");
  const [date, setDate] = useState(initial?.slice(0, 10) ?? "");
  const [time, setTime] = useState(initial?.slice(11, 19) ?? "");
  const [write, setWrite] = useState(false);
  const [done, setDone] = useState<number | null>(null);
  const [failed, setFailed] = useState<Result["failed"]>([]);
  const { data: files } = useQuery({
    queryKey: ["photo-writable"],
    queryFn: () => api.get<{ writable: boolean }>("/photos/writable"),
  });
  const canWrite = !!files?.writable && source !== "file";

  const save = async () => {
    setDone(0);
    const total: Result = { changed: 0, skipped: 0, written: 0, failed: [] };
    const body = { source, date: source === "date" ? date : undefined, time: (source === "date" && time) || undefined, write: write && canWrite };
    const ok = await attempt(async () => {
      for (let i = 0; i < ids.length; i += BATCH) {
        const r = await api.post<Result>("/photos/dates", { ...body, ids: ids.slice(i, i + BATCH) });
        total.changed += r.changed;
        total.skipped += r.skipped;
        total.written += r.written;
        total.failed.push(...r.failed);
        setDone(i + BATCH);
      }
    });
    setDone(null);
    void queryClient.invalidateQueries({
      predicate: (q) => ["photos", "photo", "photo-albums", "home", "search"].includes(String(q.queryKey[0])),
    });
    if (!ok) return;
    const skipped = total.skipped > 0 && (source === "name" ? `${count(total.skipped, "name")} without a date` : `${total.skipped.toLocaleString()} unchanged`);
    toast([`Date changed in ${count(total.changed, "item")}`, skipped].filter(Boolean).join(" · "));
    if (total.failed.length) setFailed(total.failed);
    else onClose(true);
  };

  if (failed.length)
    return (
      <Modal title="Some files were not changed" onClose={() => onClose(true)}>
        <p className="mb-4 text-sm text-soft">Their date is correct here, but it could not be written into {count(failed.length, "file")}.</p>
        <ul className="space-y-2 text-sm">
          {failed.slice(0, 200).map((f, i) => (
            <li key={i}>
              <div className="break-all">{f.name}</div>
              <div className="text-xs break-words text-faint">{f.error}</div>
            </li>
          ))}
        </ul>
      </Modal>
    );

  const option = (value: Source, text: string) => (
    <label className="flex items-center gap-2.5 text-sm">
      <input type="radio" name="source" checked={source === value} onChange={() => setSource(value)} className="accent-accent" />
      {text}
    </label>
  );
  return (
    <Modal
      title={one ? "Edit date" : `Edit date of ${count(ids.length, "item")}`}
      onClose={() => done === null && onClose(false)}
      footer={
        <>
          <Button variant="ghost" disabled={done !== null} onClick={() => onClose(false)}>
            Cancel
          </Button>
          <Button variant="primary" busy={done !== null} disabled={source === "date" && !date} onClick={() => void save()}>
            Save
          </Button>
        </>
      }
    >
      <div className="space-y-3">
        {option("date", "Set a date")}
        {source === "date" && (
          <div className="flex gap-3 pl-6">
            <label className="flex-1 text-sm">
              <span className="mb-1.5 block text-soft">Date</span>
              <input type="date" min="1800-01-01" max="9999-12-31" value={date} onChange={(e) => setDate(e.target.value)} className={inputClass} />
            </label>
            <label className="flex-1 text-sm">
              <span className="mb-1.5 block text-soft">Time (optional)</span>
              <input type="time" step={1} value={time} onChange={(e) => setTime(e.target.value)} className={inputClass} />
            </label>
          </div>
        )}
        {option("name", "Use the date in the file name")}
        {option("file", "Go back to the file's own date")}
      </div>
      {source !== "file" && (
        <label className="mt-6 flex items-start gap-2.5 border-t border-line pt-4 text-sm">
          <input type="checkbox" checked={write && canWrite} disabled={!canWrite} onChange={(e) => setWrite(e.target.checked)} className="mt-1 accent-accent" />
          <span>
            Also write it into the {one ? "file" : "files"}
            <span className="block text-xs text-faint">
              {files && !files.writable
                ? "The photo folder is read-only for the server, so the correction is only kept here."
                : "Changes the date in the file's metadata. The picture stays the same."}
            </span>
          </span>
        </label>
      )}
      {done !== null && ids.length > BATCH && <ProgressBar value={Math.min(1, done / ids.length)} className="mt-5" />}
    </Modal>
  );
}
