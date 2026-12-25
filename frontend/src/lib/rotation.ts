import type { CSSProperties } from "react";

/** Turns a video inside its parent, which has to be a size container (`container-type: size`). */
export function turned(rotation: number): CSSProperties | undefined {
  if (!rotation) return undefined;
  const sideways = rotation % 180 !== 0;
  return {
    position: "absolute",
    inset: "auto",
    top: "50%",
    left: "50%",
    width: sideways ? "100cqh" : "100cqw",
    height: sideways ? "100cqw" : "100cqh",
    maxWidth: "none",
    transform: `translate(-50%, -50%) rotate(${rotation}deg)`,
  };
}
