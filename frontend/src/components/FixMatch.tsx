import { useQuery } from "@tanstack/react-query";
import { Clapperboard, Search } from "lucide-react";
import { useState } from "react";
import { api } from "../lib/api";
import { attempt } from "../lib/ui";
import { Button, cx, Failure, inputClass, Modal, Picture } from "./ui";

interface Candidate {
  tmdb_id: number;
  title: string;
  original_title: string;
  year: number | null;
  overview: string;
  poster_url: string | null;
}

interface Unknown {
  id: number;
  parsed_title: string;
  parsed_year: number | null;
  path?: string | null;
}

/** Search in TMDB for the film or show that some files are. */
export function FixMatch({ title, onClose, onDone }: { title: Unknown; onClose: () => void; onDone: () => void }) {
  const [q, setQ] = useState(title.parsed_title);
  const [year, setYear] = useState(title.parsed_year ? String(title.parsed_year) : "");
  const [search, setSearch] = useState({ q: title.parsed_title, year: year });
  const [applying, setApplying] = useState<number | null>(null);
  const { data, error, isFetching } = useQuery({
    queryKey: ["match", title.id, search],
    queryFn: () => api.get<Candidate[]>(`/titles/${title.id}/match`, search),
    enabled: search.q !== "",
  });
  const apply = async (c: Candidate) => {
    setApplying(c.tmdb_id);
    const ok = await attempt(() => api.post(`/titles/${title.id}/match`, { tmdb_id: c.tmdb_id }), `Matched to ${c.title}`);
    setApplying(null);
    if (ok) {
      onDone();
      onClose();
    }
  };
  return (
    <Modal title="Fix match" onClose={onClose} wide>
      <p className="mb-3 text-xs break-all text-faint">{title.path}</p>
      <form
        className="mb-4 flex gap-2"
        onSubmit={(e) => {
          e.preventDefault();
          setSearch({ q: q.trim(), year: /^\d{4}$/.test(year) ? year : "" });
        }}
      >
        <input aria-label="Title" value={q} onChange={(e) => setQ(e.target.value)} className={inputClass} />
        <input
          aria-label="Year"
          placeholder="Year"
          inputMode="numeric"
          value={year}
          onChange={(e) => setYear(e.target.value)}
          className={cx(inputClass, "max-w-20")}
        />
        <Button type="submit" icon={Search} busy={isFetching}>
          Search
        </Button>
      </form>
      {error ? (
        <Failure error={error} />
      ) : (
        <ul className="min-h-48">
          {data?.map((c) => (
            <li key={c.tmdb_id}>
              <button
                type="button"
                disabled={applying !== null}
                onClick={() => void apply(c)}
                className={cx("flex w-full gap-4 rounded-xl p-2 text-left hover:bg-raised disabled:opacity-50", applying === c.tmdb_id && "animate-pulse")}
              >
                <Picture src={c.poster_url} icon={Clapperboard} className="aspect-2/3 w-14 shrink-0 rounded-md" />
                <span className="min-w-0 text-sm">
                  <span className="block font-medium">
                    {c.title} {c.year && <span className="font-normal text-faint">({c.year})</span>}
                  </span>
                  <span className="mt-1 line-clamp-3 text-xs text-soft">{c.overview}</span>
                </span>
              </button>
            </li>
          ))}
          {data?.length === 0 && <li className="py-12 text-center text-sm text-faint">No results. Try the original title or remove the year.</li>}
        </ul>
      )}
    </Modal>
  );
}
