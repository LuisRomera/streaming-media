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
    <main className="flex h-full items-center justify-center px-6">
      <form
        className="w-full max-w-80 space-y-5"
        onSubmit={(e) => {
          e.preventDefault();
          void submit();
        }}
      >
        <img src="/icon.svg" alt="" className="mx-auto size-16" />
        <h1 className="display text-center text-2xl">Streaming Media</h1>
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
        <Button type="submit" variant="primary" busy={busy} disabled={!password} className="h-10 w-full">
          Sign in
        </Button>
        <p className="text-center text-xs leading-relaxed text-faint">
          The first password is AUTH_PASSWORD, or one the server generates and prints in its log. You can change it in Settings.
        </p>
      </form>
    </main>
  );
}
