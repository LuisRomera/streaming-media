import { useQuery } from "@tanstack/react-query";
import { CircleCheck, CircleDashed } from "lucide-react";
import { useState } from "react";
import { Button, cx, Failure, Field, PageHeader, Select, Spinner } from "../components/ui";
import { api, queryClient } from "../lib/api";
import { count } from "../lib/format";
import type { TmdbSettings } from "../lib/types";
import { attempt, confirm, toast } from "../lib/ui";

const LANGUAGES: [string, string][] = [
  ["es-ES", "Español (España)"],
  ["es-MX", "Español (México)"],
  ["ca-ES", "Català"],
  ["gl-ES", "Galego"],
  ["eu-ES", "Euskara"],
  ["en-US", "English (US)"],
  ["en-GB", "English (UK)"],
  ["fr-FR", "Français"],
  ["de-DE", "Deutsch"],
  ["it-IT", "Italiano"],
  ["pt-PT", "Português (Portugal)"],
  ["pt-BR", "Português (Brasil)"],
];

interface Saved {
  tmdb: TmdbSettings;
  started: number;
  busy: number;
}

export function Settings() {
  const { data, error, refetch } = useQuery({
    queryKey: ["settings"],
    queryFn: () => api.get<{ tmdb: TmdbSettings }>("/settings"),
  });
  if (error) return <Failure error={error} retry={() => void refetch()} />;
  if (!data) return <Spinner />;
  return (
    <>
      <PageHeader title="Settings" />
      <div className="space-y-4">
        <Tmdb key={data.tmdb.language} current={data.tmdb} />
        <Password />
      </div>
    </>
  );
}

function Password() {
  const { data: me } = useQuery({ queryKey: ["me"], queryFn: () => api.get<{ auth_enabled: boolean }>("/auth/me"), staleTime: Infinity });
  const empty = { current: "", next: "", again: "" };
  const [form, setForm] = useState(empty);
  const [busy, setBusy] = useState(false);
  if (!me?.auth_enabled) return null;
  const bind = (k: keyof typeof form) => ({
    type: "password",
    value: form[k],
    onChange: (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value }),
  });
  const short = form.next !== "" && [...form.next].length < 8;
  const different = form.again !== "" && form.again !== form.next;
  const ready = form.current !== "" && form.next !== "" && !short && form.again === form.next;
  const save = async () => {
    setBusy(true);
    const ok = await attempt(
      () => api.post("/auth/password", { current: form.current, new: form.next }),
      "Password changed. Other devices have been signed out.",
    );
    if (ok) setForm(empty);
    setBusy(false);
  };
  return (
    <section className="max-w-2xl rounded-xl bg-panel p-5 md:p-6">
      <h2 className="display text-lg">Password</h2>
      <p className="mt-2 text-sm leading-relaxed text-soft">Changing it signs out every other device.</p>
      <form
        className="mt-4 space-y-4"
        onSubmit={(e) => {
          e.preventDefault();
          if (ready && !busy) void save();
        }}
      >
        <Field label="Current password" autoComplete="current-password" {...bind("current")} />
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label="New password" autoComplete="new-password" aria-invalid={short} {...bind("next")} />
          <Field label="Repeat the new password" autoComplete="new-password" aria-invalid={different} {...bind("again")} />
        </div>
        <p role="status" className={cx("text-xs", different ? "text-danger" : "text-faint")}>
          {different ? "The two passwords are different." : "At least 8 characters."}
        </p>
        <Button type="submit" variant="primary" busy={busy} disabled={!ready}>
          Change password
        </Button>
      </form>
    </section>
  );
}

function Tmdb({ current }: { current: TmdbSettings }) {
  const [key, setKey] = useState("");
  const [language, setLanguage] = useState(current.language);
  const [busy, setBusy] = useState(false);
  const entered = key.trim();
  const changed = entered !== "" || language !== current.language;
  const languages = LANGUAGES.some(([l]) => l === current.language)
    ? LANGUAGES
    : [[current.language, current.language] as [string, string], ...LANGUAGES];

  const store = (tmdb: TmdbSettings) => {
    queryClient.setQueryData(["settings"], { tmdb });
    void queryClient.invalidateQueries({ queryKey: ["system"] });
  };
  const save = async () => {
    setBusy(true);
    await attempt(async () => {
      const r = await api.put<Saved>("/settings/tmdb", {
        key: entered || undefined,
        language: language === current.language ? undefined : language,
      });
      setKey("");
      store(r.tmdb);
      toast(
        r.busy
          ? "Saved. A library is being scanned; refresh its metadata when it finishes."
          : r.started
            ? `Saved. Updating ${count(r.started, "library", "libraries")}.`
            : "Saved",
      );
    });
    setBusy(false);
  };
  const remove = async () => {
    const yes = await confirm({
      title: "Remove the TMDB key?",
      body: "Details and posters already downloaded are kept. New titles won't be looked up.",
      action: "Remove key",
      danger: true,
    });
    if (yes) await attempt(async () => store((await api.delete<{ tmdb: TmdbSettings }>("/settings/tmdb")).tmdb));
  };

  const Status = current.configured ? CircleCheck : CircleDashed;
  return (
    <section className="max-w-2xl rounded-xl bg-panel p-5 md:p-6">
      <h2 className="display text-lg">Movies and TV shows</h2>
      <p className="mt-2 text-sm leading-relaxed text-soft">
        Posters, plots and cast come from The Movie Database (TMDB). It needs a free key, which you can get from{" "}
        <a
          href="https://www.themoviedb.org/settings/api"
          target="_blank"
          rel="noreferrer"
          className="text-accent hover:underline"
        >
          your TMDB account
        </a>
        .
      </p>
      <p className="mt-4 flex items-center gap-2 text-sm">
        <Status className={current.configured ? "size-4 text-accent" : "size-4 text-faint"} />
        {current.configured
          ? `Key ending in ${current.hint}${current.saved ? "" : ", from the server's TMDB_API_KEY variable"}`
          : "No key yet"}
      </p>
      <form
        className="mt-4 space-y-4"
        onSubmit={(e) => {
          e.preventDefault();
          if (changed && !busy) void save();
        }}
      >
        <Field
          label={current.configured ? "Replace the key" : "API key or read access token"}
          type="password"
          autoComplete="new-password"
          spellCheck={false}
          value={key}
          onChange={(e) => setKey(e.target.value)}
        />
        <div className="text-sm">
          <span className="mb-1.5 block text-soft">Language of titles and plots</span>
          <Select label="Language of titles and plots" value={language} options={languages} onChange={setLanguage} />
        </div>
        <div className="flex gap-2">
          <Button type="submit" variant="primary" busy={busy} disabled={!changed}>
            Save
          </Button>
          {current.saved && (
            <Button variant="danger" onClick={() => void remove()}>
              Remove key
            </Button>
          )}
        </div>
      </form>
    </section>
  );
}
