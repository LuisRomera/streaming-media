import { useEffect } from "react";
import { create } from "zustand";
import { queryClient } from "./api";
import type { Job } from "./types";
import { toast } from "./ui";

export interface FileOp {
  id: string;
  op: string;
  status: "running" | "done" | "error";
  name: string;
  done_bytes: number;
  message: string | null;
}

type ServerEvent =
  | ({ type: "job" } & Job)
  | { type: "library_changed"; library_id: number }
  | { type: "enrich"; remaining: number; current: string }
  | ({ type: "file_op" } & FileOp);

interface Live {
  jobs: Record<number, Job>;
  enrich: { remaining: number; current: string } | null;
  ops: Record<string, FileOp>;
}

export const useLive = create<Live>(() => ({ jobs: {}, enrich: null, ops: {} }));

const without = <T>(o: Record<string, T>, key: string | number) => {
  const copy = { ...o };
  delete copy[key];
  return copy;
};

/** Refetches library data at most every few seconds while a scan is running. */
let refresh: ReturnType<typeof setTimeout> | undefined;
function scheduleRefresh(delay: number) {
  refresh ??= setTimeout(() => {
    refresh = undefined;
    void queryClient.invalidateQueries({ predicate: (q) => !["me", "playback", "fs"].includes(String(q.queryKey[0])) });
  }, delay);
}

function handle(e: ServerEvent) {
  switch (e.type) {
    case "job":
      if (e.status === "running") {
        useLive.setState((s) => ({ jobs: { ...s.jobs, [e.library_id]: e } }));
      } else {
        useLive.setState((s) => ({ jobs: without(s.jobs, e.library_id) }));
        if (e.message) toast(e.message, true);
        scheduleRefresh(200);
      }
      break;
    case "library_changed":
      scheduleRefresh(300);
      break;
    case "enrich":
      useLive.setState({ enrich: e.remaining > 0 ? e : null });
      if (e.remaining === 0) scheduleRefresh(500);
      break;
    case "file_op":
      if (e.status === "running") {
        useLive.setState((s) => ({ ops: { ...s.ops, [e.id]: e } }));
      } else {
        useLive.setState((s) => ({ ops: without(s.ops, e.id) }));
        if (e.status === "error") toast(e.message ?? "The operation failed", true);
        void queryClient.invalidateQueries({ queryKey: ["fs"] });
        if (e.op === "delete") void queryClient.invalidateQueries({ queryKey: ["trash"] });
      }
      break;
  }
}

export function useServerEvents(enabled: boolean) {
  useEffect(() => {
    if (!enabled) return;
    const source = new EventSource("/api/events");
    source.onopen = () => useLive.setState({ jobs: {}, ops: {} });
    source.onmessage = (m) => handle(JSON.parse(m.data as string) as ServerEvent);
    return () => source.close();
  }, [enabled]);
}
