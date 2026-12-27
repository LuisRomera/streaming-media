import { onCleanup, useContext, type Accessor } from "solid-js";
import type { Key } from "./platform";
import { Active, layers } from "./ui";

type Handler = (key: Key, e: KeyboardEvent) => boolean;
const handlers: { active: Accessor<boolean>; run: Handler }[] = [];

/** What a screen does by itself with the remote, while it is the one shown. It returns whether it used the key. */
export function useKeys(run: Handler) {
  const h = { active: useContext(Active), run };
  handlers.push(h);
  onCleanup(() => handlers.splice(handlers.indexOf(h), 1));
}
export function handled(key: Key, e: KeyboardEvent): boolean {
  if (layers.length) return false;
  for (let i = handlers.length - 1; i >= 0; i--) if (handlers[i].active() && handlers[i].run(key, e)) return true;
  return false;
}
