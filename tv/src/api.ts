import { createSignal } from "solid-js";

export class ApiError extends Error {
  constructor(
    public status: number,
    message: string,
  ) {
    super(message);
  }
}

type Params = Record<string, string | number | boolean | null | undefined>;

export function qs(params: Params): string {
  const p = new URLSearchParams();
  for (const [k, v] of Object.entries(params)) if (v !== undefined && v !== null && v !== "" && v !== false) p.set(k, String(v));
  const s = p.toString();
  return s ? `?${s}` : "";
}

/** null: not known yet. */
export const [signedIn, setSignedIn] = createSignal<boolean | null>(null);

async function request<T>(method: string, path: string, body?: unknown, init?: RequestInit): Promise<T> {
  let res: Response;
  try {
    res = await fetch(`/api${path}`, {
      method,
      headers: body === undefined ? undefined : { "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
      ...init,
    });
  } catch {
    throw new ApiError(0, "The server can't be reached");
  }
  if (!res.ok) {
    const data = (await res.json().catch(() => null)) as { error?: string } | null;
    if (res.status === 401) setSignedIn(false);
    throw new ApiError(res.status, data?.error ?? `The server answered with an error (${res.status})`);
  }
  return (await res.json()) as T;
}

export const api = {
  get: <T>(path: string, params: Params = {}) => request<T>("GET", path + qs(params)),
  post: <T = unknown>(path: string, body?: unknown) => request<T>("POST", path, body),
  put: <T = unknown>(path: string, body?: unknown, init?: RequestInit) => request<T>("PUT", path, body, init),
  delete: <T = unknown>(path: string, init?: RequestInit) => request<T>("DELETE", path, undefined, init),
};

export const errorText = (e: unknown) => (e instanceof Error ? e.message : "Something went wrong");
export const artwork = (name: string) => `/api/artwork/${name}`;
export const thumb = (id: number, size: "sm" | "md" | "lg", rotation?: number) =>
  `/api/files/${id}/thumb/${size}${rotation === undefined ? "" : `?r=${rotation}`}`;
