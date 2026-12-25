import { useQuery } from "@tanstack/react-query";
import { Copy, Link2, Trash2 } from "lucide-react";
import { useState } from "react";
import { api, queryClient } from "../lib/api";
import { shortDateTime } from "../lib/format";
import type { Share } from "../lib/types";
import { attempt, toast } from "../lib/ui";
import { Button, IconButton, inputClass, Modal, Select, Spinner } from "./ui";

/** The clipboard API only exists over HTTPS, and most home servers are plain HTTP. */
async function copy(field: HTMLInputElement | null, text: string) {
  try {
    await navigator.clipboard.writeText(text);
    toast("Link copied");
  } catch {
    field?.select();
    if (field && document.execCommand("copy")) toast("Link copied");
    else toast("Copy the selected link", true);
  }
}

export function ShareAlbum({ album, onClose }: { album: { id: number; name: string }; onClose: () => void }) {
  const [days, setDays] = useState("7");
  const [busy, setBusy] = useState(false);
  const key = ["shares", album.id];
  const { data } = useQuery({ queryKey: key, queryFn: () => api.get<Share[]>(`/photos/albums/${album.id}/shares`), staleTime: 0 });
  const refresh = () => queryClient.invalidateQueries({ queryKey: key });
  const create = async () => {
    setBusy(true);
    await attempt(() => api.post(`/photos/albums/${album.id}/shares`, { days: Number(days) }));
    setBusy(false);
    void refresh();
  };
  return (
    <Modal title={`Share “${album.name}”`} onClose={onClose}>
      <p className="mb-5 text-sm text-soft">
        Anyone with the link can see this album without a password, including what you add to it later, until the link expires. They
        can't see anything else. Videos are sent as they are, with their date and place if they have them.
      </p>
      <div className="mb-5 flex items-center gap-2.5">
        <Select
          label="The link lasts"
          value={days}
          onChange={setDays}
          options={[
            ["1", "1 day"],
            ["7", "1 week"],
            ["30", "1 month"],
            ["90", "3 months"],
          ]}
        />
        <Button variant="primary" icon={Link2} busy={busy} onClick={() => void create()}>
          Create link
        </Button>
      </div>
      {!data ? (
        <Spinner className="py-4!" />
      ) : (
        <ul className="space-y-4">
          {data.map((s) => {
            const url = `${window.location.origin}/s/${s.token}`;
            return (
              <li key={s.id}>
                <div className="flex items-center gap-1">
                  <input
                    readOnly
                    aria-label="Link"
                    value={url}
                    className={inputClass}
                    onFocus={(e) => e.currentTarget.select()}
                  />
                  <IconButton
                    icon={Copy}
                    label="Copy link"
                    onClick={(e) => void copy(e.currentTarget.parentElement?.querySelector("input") ?? null, url)}
                  />
                  <IconButton
                    icon={Trash2}
                    label="Stop sharing"
                    onClick={() => void attempt(() => api.delete(`/shares/${s.id}`), "The link no longer works").then(refresh)}
                  />
                </div>
                <p className="mt-1 text-xs text-faint">Until {shortDateTime(s.expires_at)}</p>
              </li>
            );
          })}
        </ul>
      )}
      {["localhost", "127.0.0.1"].includes(window.location.hostname) && (
        <p className="mt-5 text-xs text-faint">
          This page is open as “{window.location.hostname}”, so the link only works on this computer. Open it with the address of the server to share it.
        </p>
      )}
    </Modal>
  );
}
