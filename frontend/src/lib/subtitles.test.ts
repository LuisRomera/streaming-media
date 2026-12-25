import { expect, test } from "vitest";
import { sameLanguage } from "./subtitles";

test("languages written in different ways", () => {
  expect(sameLanguage("spa", "es")).toBe(true);
  expect(sameLanguage("es-ES", "es")).toBe(true);
  expect(sameLanguage("Director's comments", "director's comments")).toBe(true);
  expect(sameLanguage("eng", "es")).toBe(false);
  expect(sameLanguage(null, undefined)).toBe(false);
});
