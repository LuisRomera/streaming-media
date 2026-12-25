import { useState } from "react";
import { Button, Field } from "../components/ui";
import { api, errorText, queryClient } from "../lib/api";

export function Login() {
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const submit = async () => {
    setBusy(true);
    setError(null);
    try {
      await api.post("/auth/login", { password });
      await queryClient.resetQueries();
    } catch (e) {
      setError(errorText(e));
      setBusy(false);
    }
  };
  return (
    <main className="relative isolate flex h-full items-center justify-center overflow-hidden px-6">
      {/* The colours of the icon, out of focus. */}
      <div aria-hidden className="absolute inset-0 -z-10 bg-[radial-gradient(60%_50%_at_30%_15%,#2f4a72_0%,transparent_70%),radial-gradient(50%_45%_at_80%_85%,#1d3a5f_0%,transparent_70%)] opacity-70" />
      <form
        className="glass menu-in w-full max-w-96 space-y-5 rounded-3xl p-8"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <img src="/icon.svg" alt="" className="mx-auto size-16" />
        <h1 className="display text-center text-[26px]">Streaming Media</h1>
        <Field
          label="Password"
          type="password"
          autoComplete="current-password"
          autoFocus
          value={password}
          onChange={(e) => setPassword(e.target.value)}
        />
        {error && (
          <p role="alert" className="text-sm text-danger">
            {error}
          </p>
        )}
        <Button type="submit" variant="primary" busy={busy} disabled={!password} className="h-11 w-full text-sm">
          Sign in
        </Button>
        <p className="text-center text-xs leading-relaxed text-faint">
          The first password is AUTH_PASSWORD, or one the server generates and prints in its log. You can change it in Settings.
        </p>
      </form>
    </main>
  );
}
