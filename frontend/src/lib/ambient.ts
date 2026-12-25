import { useEffect } from "react";
import { create } from "zustand";

/** Picture whose colours light the background of the page. */
export const useAmbient = create<{ image: string | null }>(() => ({ image: null }));

export function useAmbientImage(image: string | null | undefined) {
  useEffect(() => {
    if (!image) return;
    useAmbient.setState({ image });
    // The next page may have set its own already.
    return () => useAmbient.setState((s) => (s.image === image ? { image: null } : s));
  }, [image]);
}
