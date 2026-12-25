import { useQuery } from "@tanstack/react-query";
import { ChevronRight, CornerLeftUp, Folder, FolderPlus, HardDrive } from "lucide-react";
import { useState } from "react";
import { api } from "../lib/api";
import type { FsEntry } from "../lib/types";
import { attempt, prompt } from "../lib/ui";
import { Button, Failure, Modal, Spinner } from "./ui";

export interface Root {
  path: string;
  name: string;
  free: number | null;
  total: number | null;
  writable: boolean;
}
export interface Listing {
  path: string;
  parent: string | null;
  entries: FsEntry[];
}

export const useRoots = () => useQuery({ queryKey: ["fs", "roots"], queryFn: () => api.get<Root[]>("/fs/roots") });
export const useListing = (path: string | null) =>
  useQuery({
    queryKey: ["fs", "list", path],
    queryFn: ({ signal }) => api.get<Listing>("/fs/list", { path }, signal),
    enabled: path !== null,
    staleTime: 5_000,
  });

export function FolderPicker({
  title,
  action,
  start = null,
  onPick,
  onClose,
}: {
  title: string;
  action: string;
  start?: string | null;
  onPick: (path: string) => void;
  onClose: () => void;
}) {
  const [path, setPath] = useState<string | null>(start);
  const roots = useRoots();
  const listing = useListing(path);
  const row = "flex w-full items-center gap-3 rounded-xl px-3 py-2.5 text-left text-sm hover:bg-raised";
  const create = async () => {
    const name = await prompt({ title: "New folder", label: "Name", action: "Create" });
    if (!name) return;
    await attempt(async () => {
      const r = await api.post<{ path: string }>("/fs/mkdir", { dir: path, name });
      await listing.refetch();
      setPath(r.path);
    });
  };
  const error = path === null ? roots.error : listing.error;
  return (
    <Modal
      title={title}
      onClose={onClose}
      footer={
        <>
          <Button variant="ghost" icon={FolderPlus} disabled={!path} className="mr-auto" onClick={() => void create()}>
            New folder
          </Button>
          <Button variant="primary" disabled={!path} onClick={() => path && onPick(path)}>
            {action}
          </Button>
        </>
      }
    >
      <p className="mb-2 text-xs break-all text-faint">{path ?? "Choose a location"}</p>
      <div className="h-72 overflow-y-auto">
        {path !== null && (
          <button type="button" className={row} onClick={() => setPath(listing.data?.parent ?? null)}>
            <CornerLeftUp className="size-4 text-faint" /> Up one level
          </button>
        )}
        {error ? (
          <Failure error={error} />
        ) : path === null ? (
          roots.data?.map((r) => (
            <button key={r.path} type="button" className={row} onClick={() => setPath(r.path)}>
              <HardDrive className="size-4 text-faint" /> <span className="min-w-0 flex-1 truncate">{r.path}</span>
            </button>
          ))
        ) : listing.data ? (
          listing.data.entries
            .filter((e) => e.is_dir && !e.name.startsWith("."))
            .map((e) => (
              <button key={e.path} type="button" className={row} onClick={() => setPath(e.path)}>
                <Folder className="size-4 text-faint" /> <span className="min-w-0 flex-1 truncate">{e.name}</span>
                <ChevronRight className="size-4 text-faint" />
              </button>
            ))
        ) : (
          <Spinner />
        )}
      </div>
    </Modal>
  );
}
