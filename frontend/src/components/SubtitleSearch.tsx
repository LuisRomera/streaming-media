import { useQuery } from "@tanstack/react-query";
import { BadgeCheck, Download, Ear, Languages, Target } from "lucide-react";
import { useState } from "react";
import { api } from "../lib/api";
import { count, language } from "../lib/format";
import { SUBTITLE_LANGUAGES } from "../lib/subtitles";
import type { FoundSubtitle, SubtitleTrack } from "../lib/types";
import { attempt } from "../lib/ui";
import { Failure, IconButton, Modal, Select, Spinner } from "./ui";

/** Searches OpenSubtitles for a video and downloads the chosen ones. */
export function SubtitleSearch({
  file,
  languages,
  onPick,
  onClose,
}: {
  file: number;
  languages: string[];
  onPick: (track: SubtitleTrack) => void;
  onClose: () => void;
}) {
  const [chosen, setChosen] = useState(languages[0] ?? "en");
  const [busy, setBusy] = useState<number | null>(null);
  const { data, error, refetch } = useQuery({
    queryKey: ["subtitle-search", file, chosen],
    queryFn: () => api.get<FoundSubtitle[]>(`/files/${file}/subtitles/search`, { language: chosen }),
  });
  const codes = [...new Set([...languages, ...SUBTITLE_LANGUAGES])];
  const pick = async (s: FoundSubtitle) => {
    setBusy(s.id);
    await attempt(async () => {
      const { id, language, release, hearing_impaired } = s;
      onPick(await api.post<SubtitleTrack>(`/files/${file}/subtitles`, { id, language, release, hearing_impaired }));
    });
    setBusy(null);
  };
  return (
    <Modal title="Find subtitles" onClose={onClose} wide>
      <Select label="Language" icon={Languages} value={chosen} options={codes.map((c) => [c, language(c) ?? c])} onChange={setChosen} />
      <div className="mt-4 min-h-56">
        {error ? (
          <Failure error={error} retry={() => void refetch()} />
        ) : !data ? (
          <Spinner />
        ) : data.length === 0 ? (
          <p className="py-16 text-center text-sm text-soft">There are none in this language.</p>
        ) : (
          <ul className="-mx-2">
            {data.map((s) => (
              <li key={s.id} className="flex items-center gap-3 rounded-xl px-2 py-2 hover:bg-raised">
                <div className="min-w-0 flex-1">
                  <p className="text-sm break-words">{s.release || "Without a name"}</p>
                  <p className="mt-0.5 flex flex-wrap items-center gap-x-3 gap-y-0.5 text-xs text-faint">
                    {s.exact && (
                      <span className="flex items-center gap-1 text-accent">
                        <Target size={12} /> Made for this file
                      </span>
                    )}
                    {s.trusted && (
                      <span className="flex items-center gap-1">
                        <BadgeCheck size={12} /> Trusted author
                      </span>
                    )}
                    {s.hearing_impaired && (
                      <span className="flex items-center gap-1">
                        <Ear size={12} /> Describes sounds
                      </span>
                    )}
                    {s.automatic && <span>Machine translated</span>}
                    <span>{count(s.downloads, "download")}</span>
                  </p>
                </div>
                <IconButton icon={Download} label={`Download ${s.release}`} disabled={busy !== null} onClick={() => void pick(s)} />
              </li>
            ))}
          </ul>
        )}
      </div>
      <Attribution />
    </Modal>
  );
}

export const Attribution = () => (
  <p className="mt-4 text-xs text-faint">
    Subtitles provided by{" "}
    <a href="https://opensubtitles.com" target="_blank" rel="noreferrer" className="text-accent hover:underline">
      OpenSubtitles.com
    </a>
  </p>
);
