import { useQuery } from "@tanstack/react-query";
import { ImageUp, MoreHorizontal, Pause, Pencil, Play, Plus, Radio as RadioIcon, Search, Trash2 } from "lucide-react";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { COVER_HEIGHT } from "../components/cards";
import { VirtualGrid } from "../components/scroll";
import { StationTile } from "../components/station";
import { Button, cx, Empty, Failure, Field, inputClass, Menu, Modal, PageHeader, Spinner } from "../components/ui";
import { api, artwork, queryClient } from "../lib/api";
import { currentTrack, music, useMusic } from "../lib/music";
import { address, asTrack } from "../lib/radio";
import type { Radio } from "../lib/types";
import { attempt, confirm } from "../lib/ui";

const KEY = ["radios"];
const plain = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

export function RadioPage() {
  const { data, error, refetch } = useQuery({ queryKey: KEY, queryFn: () => api.get<Radio[]>("/music/radios") });
  const [text, setText] = useState("");
  const [editing, setEditing] = useState<Radio | "new" | null>(null);
  const current = useMusic((s) => currentTrack(s)?.stream);
  const playing = useMusic((s) => s.playing);
  const remove = async (r: Radio) => {
    if (!(await confirm({ title: `Remove “${r.name}”?`, body: "You can add it again with its address.", action: "Remove", danger: true }))) return;
    await attempt(() => api.delete(`/music/radios/${r.id}`));
    void queryClient.invalidateQueries({ queryKey: KEY });
  };
  const wanted = plain(text.trim());
  const shown = data?.filter((r) => plain(`${r.name} ${r.genre ?? ""}`).includes(wanted));
  return (
    <>
      <PageHeader title="Radio">
        {!!data?.length && (
          <label className="relative">
            <Search className="pointer-events-none absolute top-1/2 left-3.5 size-4 -translate-y-1/2 text-faint" />
            <input
              type="search"
              aria-label="Find a station"
              placeholder="Find a station"
              value={text}
              onChange={(e) => setText(e.target.value)}
              className={cx(inputClass, "h-9 w-52 rounded-full! py-0 pl-10!")}
            />
          </label>
        )}
        <Button icon={Plus} onClick={() => setEditing("new")}>
          Add station
        </Button>
      </PageHeader>
      {error ? (
        <Failure error={error} retry={() => void refetch()} />
      ) : !shown ? (
        <Spinner />
      ) : shown.length === 0 ? (
        <Empty icon={RadioIcon} title={wanted ? "No stations found" : "No stations yet"}>
          {wanted ? "Try another name or genre." : "Add one with the address of its stream."}
        </Empty>
      ) : (
        <VirtualGrid
          items={shown}
          minWidth={136}
          gap={16}
          height={COVER_HEIGHT}
          itemKey={(r) => r.id}
          render={(r, i) => {
            const isCurrent = r.url === current;
            const Icon = isCurrent && playing ? Pause : Play;
            return (
              <div className="group relative">
                <button
                  type="button"
                  aria-label={`${isCurrent && playing ? "Pause" : "Play"} ${r.name}`}
                  // The rest of the list follows with the buttons of the player.
                  onClick={() => (isCurrent ? music.toggle() : music.play(shown.map(asTrack), i))}
                  className="block w-full text-left"
                >
                  <div className="frame relative">
                    <StationTile name={r.name} image={r.image && artwork(r.image)} className="aspect-square" />
                    <span
                      className={cx(
                        "absolute top-2.5 right-2.5 flex size-10 items-center justify-center rounded-full bg-ink text-bg shadow-lg transition-opacity",
                        !isCurrent && "opacity-0 group-focus-within:opacity-100 group-hover:opacity-100",
                      )}
                    >
                      <Icon size={17} fill="currentColor" />
                    </span>
                  </div>
                  <span className={cx("block truncate pt-2.5 pr-8 text-sm font-medium", isCurrent && "text-accent")}>{r.name}</span>
                  <span className="block truncate pr-8 text-[13px] text-faint">{r.genre ?? "Radio"}</span>
                </button>
                <span className="absolute right-0 bottom-0.5">
                  <Menu
                    icon={MoreHorizontal}
                    label={`Options of ${r.name}`}
                    items={[
                      { label: "Edit", icon: Pencil, onSelect: () => setEditing(r) },
                      { label: "Remove", icon: Trash2, danger: true, onSelect: () => void remove(r) },
                    ]}
                  />
                </span>
              </div>
            );
          }}
        />
      )}
      {editing && <StationForm station={editing === "new" ? null : editing} onClose={() => setEditing(null)} />}
    </>
  );
}

function StationForm({ station, onClose }: { station: Radio | null; onClose: () => void }) {
  const [name, setName] = useState(station?.name ?? "");
  const [url, setUrl] = useState(station?.url ?? "");
  const [genre, setGenre] = useState(station?.genre ?? "");
  // A new picture, `null` to have none, or `undefined` to leave the one there is.
  const [picture, setPicture] = useState<File | null>();
  const [preview, setPreview] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [created, setCreated] = useState<number>();
  const chooser = useRef<HTMLInputElement>(null);
  useEffect(() => {
    if (!picture) return setPreview(null);
    const address = URL.createObjectURL(picture);
    setPreview(address);
    return () => URL.revokeObjectURL(address);
  }, [picture]);
  const image = picture === undefined ? station?.image && artwork(station.image) : preview;
  const save = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    const body = { name, url: address(url), genre: genre.trim() || null };
    const saved = await attempt(async () => {
      let id = station?.id ?? created;
      if (id) await api.put(`/music/radios/${id}`, body);
      else {
        id = (await api.post<{ id: number }>("/music/radios", body)).id;
        // If only the picture fails, saving again doesn't add the station twice.
        setCreated(id);
      }
      if (picture) await api.put(`/music/radios/${id}/image`, picture);
      else if (picture === null) await api.delete(`/music/radios/${id}/image`);
    });
    setBusy(false);
    void queryClient.invalidateQueries({ queryKey: KEY });
    if (saved) onClose();
  };
  return (
    <Modal
      title={station ? "Edit station" : "Add station"}
      onClose={onClose}
      footer={
        <>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="primary" type="submit" form="station" busy={busy} disabled={!name.trim() || !url.trim()}>
            Save
          </Button>
        </>
      }
    >
      <form id="station" onSubmit={(e) => void save(e)} className="space-y-4">
        <div className="flex items-center gap-4">
          <StationTile name={name.trim() || "Radio"} image={image} className="frame size-24 shrink-0" />
          <div className="min-w-0 space-y-2">
            <div className="flex flex-wrap gap-2">
              <Button icon={ImageUp} onClick={() => chooser.current?.click()}>
                {image ? "Change image" : "Choose image"}
              </Button>
              {image && (
                <Button icon={Trash2} onClick={() => setPicture(null)}>
                  Remove
                </Button>
              )}
            </div>
            <p className="text-[13px] text-faint">A logo or a photo. Without one, the name is shown.</p>
          </div>
          <input
            ref={chooser}
            type="file"
            accept="image/png,image/jpeg,image/webp,image/gif"
            aria-label="Image of the station"
            hidden
            onChange={(e) => {
              const f = e.target.files?.[0];
              if (f) setPicture(f);
              e.target.value = "";
            }}
          />
        </div>
        <Field label="Name" value={name} onChange={(e) => setName(e.target.value)} maxLength={100} autoFocus />
        <Field label="Address of the stream" placeholder="https://" value={url} onChange={(e) => setUrl(e.target.value)} inputMode="url" autoCapitalize="none" spellCheck={false} />
        <Field label="Genre (optional)" value={genre} onChange={(e) => setGenre(e.target.value)} maxLength={100} />
        <p className="text-[13px] text-faint">Use the direct address of the audio, usually ending in .mp3 or .aac, not the page of the station.</p>
      </form>
    </Modal>
  );
}
