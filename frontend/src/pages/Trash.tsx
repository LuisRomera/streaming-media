import { useQuery } from "@tanstack/react-query";
import { Check, File as FileIcon, RotateCcw, Trash2, X } from "lucide-react";
import { useEffect, useState } from "react";
import { VirtualList } from "../components/scroll";
import { Button, cx, Empty, Failure, IconButton, PageHeader, Spinner } from "../components/ui";
import { api, queryClient } from "../lib/api";
import { bytes, count } from "../lib/format";
import type { Trash as Data } from "../lib/types";
import { attempt, confirm, toast } from "../lib/ui";
import { FILE_ICONS } from "./Files";

const daysLeft = (iso: string) => Math.max(0, Math.ceil((new Date(iso).getTime() - Date.now()) / 86_400_000));

/** Deleted files, until they expire. */
export function Trash() {
  const { data, error, refetch } = useQuery({ queryKey: ["trash"], queryFn: () => api.get<Data>("/trash"), staleTime: 0 });
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [busy, setBusy] = useState<"restore" | "erase" | null>(null);
  const items = data?.items;
  useEffect(() => {
    if (items) setSelected((s) => new Set(items.filter((i) => s.has(i.id)).map((i) => i.id)));
  }, [items]);

  const run = async (kind: "restore" | "erase", ids: string[]) => {
    setBusy(kind);
    await attempt(async () => {
      const r = await api.post<{ restored?: string[]; erased?: number; failed: { error: string }[] }>(`/trash/${kind}`, { ids });
      const n = r.restored?.length ?? r.erased ?? 0;
      if (n) toast(kind === "restore" ? `${count(n, "item")} back in place` : `${count(n, "item")} deleted`);
      if (r.failed[0]) toast(r.failed[0].error, true);
    });
    setBusy(null);
    for (const key of ["trash", "fs"]) void queryClient.invalidateQueries({ queryKey: [key] });
  };
  const erase = async (ids: string[], all = false) => {
    const size = items?.filter((i) => ids.includes(i.id)).reduce((n, i) => n + i.size, 0) ?? 0;
    const yes = await confirm({
      title: all ? "Empty the trash?" : `Delete ${count(ids.length, "item")} for good?`,
      body: `This frees ${bytes(size)} on the server and can't be undone.`,
      action: all ? "Empty trash" : "Delete for good",
      danger: true,
    });
    if (yes) await run("erase", ids);
  };
  const toggle = (id: string) =>
    setSelected((s) => {
      const next = new Set(s);
      if (!next.delete(id)) next.add(id);
      return next;
    });

  const chosen = [...selected];
  return (
    <>
      <PageHeader title="Trash">
        {items && items.length > 0 && selected.size === 0 && (
          <Button variant="danger" icon={Trash2} busy={busy === "erase"} onClick={() => void erase(items.map((i) => i.id), true)}>
            Empty trash
          </Button>
        )}
      </PageHeader>
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !data || !items ? (
        <Spinner />
      ) : items.length === 0 ? (
        <Empty icon={Trash2} title="The trash is empty">
          What you delete stays here for {data.days} days, in case you want it back.
        </Empty>
      ) : (
        <>
          <div className="sticky top-(--header) z-10 -mx-2 mb-2 flex min-h-12 flex-wrap items-center gap-2 bg-bg px-2 py-1.5 text-sm text-soft">
            {selected.size > 0 ? (
              <>
                <IconButton icon={X} label="Clear selection" onClick={() => setSelected(new Set())} />
                <span className="mr-2 text-ink">{count(selected.size, "item")}</span>
                <Button icon={RotateCcw} busy={busy === "restore"} onClick={() => void run("restore", chosen)}>
                  Restore
                </Button>
                <Button variant="danger" icon={Trash2} busy={busy === "erase"} onClick={() => void erase(chosen)}>
                  Delete for good
                </Button>
              </>
            ) : (
              <p>
                {count(items.length, "item")} taking up {bytes(data.size)}. Each one is deleted for good after {data.days} days.
              </p>
            )}
          </div>
          <VirtualList
            items={items}
            rowHeight={60}
            itemKey={(i) => i.id}
            render={(i) => {
              const Icon = FILE_ICONS[i.kind] ?? FileIcon;
              const on = selected.has(i.id);
              const left = daysLeft(i.expires_at);
              return (
                <div className={cx("flex h-14 items-center gap-3 rounded-xl px-2 text-sm hover:bg-panel", on && "bg-tint/60 hover:bg-tint/60")}>
                  <button type="button" aria-pressed={on} aria-label={`Select ${i.name}`} onClick={() => toggle(i.id)} className="flex min-w-0 flex-1 items-center gap-3 self-stretch text-left">
                    <span className={cx("flex size-5 shrink-0 items-center justify-center rounded-md border-2 border-line", on && "border-accent bg-accent text-accent-ink")}>
                      {on && <Check size={13} strokeWidth={3} />}
                    </span>
                    <Icon className={cx("size-5 shrink-0", i.is_dir ? "text-accent/80" : "text-faint")} strokeWidth={1.6} />
                    <span className="min-w-0">
                      <span className="block truncate" title={i.path}>
                        {i.name}
                      </span>
                      <span className="block truncate text-xs text-faint">{i.dir}</span>
                    </span>
                  </button>
                  <span className="hidden w-32 text-right text-xs text-faint tabular-nums sm:block">
                    {i.is_dir && `${count(i.files, "file")}, `}
                    {bytes(i.size)}
                  </span>
                  <span className={cx("w-20 text-right text-xs tabular-nums", left <= 3 ? "text-danger" : "text-faint")}>{count(left, "day")} left</span>
                  <IconButton icon={RotateCcw} label={`Restore ${i.name}`} size={17} disabled={busy !== null} onClick={() => void run("restore", [i.id])} />
                </div>
              );
            }}
          />
        </>
      )}
    </>
  );
}
