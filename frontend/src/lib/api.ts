import { QueryClient } from "@tanstack/react-query";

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
  for (const [k, v] of Object.entries(params)) {
    if (v !== undefined && v !== null && v !== "" && v !== false) p.set(k, String(v));
  }
  const s = p.toString();
  return s ? `?${s}` : "";
}

async function request<T>(method: string, path: string, body?: unknown, init?: RequestInit): Promise<T> {
  const raw = body instanceof Blob;
  let res: Response;
  try {
    res = await fetch(`/api${path}`, {
      method,
      headers: body === undefined || raw ? undefined : { "Content-Type": "application/json" },
      body: body === undefined ? undefined : raw ? body : JSON.stringify(body),
      ...init,
    });
  } catch (e) {
    if (e instanceof DOMException && e.name === "AbortError") throw e;
    throw new ApiError(0, "The server can't be reached");
  }
  if (!res.ok) {
    const data = (await res.json().catch(() => null)) as { error?: string } | null;
    if (res.status === 401) void queryClient.invalidateQueries({ queryKey: ["me"] });
    throw new ApiError(res.status, data?.error ?? `The server answered with an error (${res.status})`);
  }
  return (await res.json()) as T;
}

export const api = {
  get: <T>(path: string, params: Params = {}, signal?: AbortSignal) =>
    request<T>("GET", path + qs(params), undefined, { signal }),
  post: <T = unknown>(path: string, body?: unknown) => request<T>("POST", path, body),
  put: <T = unknown>(path: string, body?: unknown, init?: RequestInit) => request<T>("PUT", path, body, init),
  patch: <T = unknown>(path: string, body?: unknown) => request<T>("PATCH", path, body),
  delete: <T = unknown>(path: string, body?: unknown, init?: RequestInit) =>
    request<T>("DELETE", path, body, init),
};

export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 60_000,
      gcTime: 10 * 60_000,
      refetchOnWindowFocus: false,
      retry: (n, e) => n < 2 && !(e instanceof ApiError && e.status >= 400 && e.status < 500),
    },
  },
});

export const artwork = (name: string) => `/api/artwork/${name}`;
/** The server turns the image itself; `rotation` only tells its versions apart in the browser's cache. */
export const thumb = (id: number, size: "sm" | "md" | "lg", rotation?: number) =>
  `/api/files/${id}/thumb/${size}${rotation === undefined ? "" : `?r=${rotation}`}`;
export const fsDownload = (path: string) => `/api/fs/download${qs({ path })}`;

export function errorText(e: unknown): string {
  return e instanceof Error ? e.message : "Something went wrong";
}

/** Starts a browser download without leaving the page. */
export function download(url: string) {
  const a = document.createElement("a");
  a.href = url;
  a.download = "";
  document.body.append(a);
  a.click();
  a.remove();
}

export async function downloadZip(selection: { ids?: number[]; paths?: string[] }) {
  const { url } = await api.post<{ url: string }>("/downloads", selection);
  download(url);
}
