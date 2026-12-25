/** Languages for subtitles, with the codes of OpenSubtitles. */
export const SUBTITLE_LANGUAGES = [
  "es", "en", "ca", "gl", "eu", "fr", "de", "it", "pt-pt", "pt-br", "nl", "pl", "ro", "sv", "no", "da", "fi", "is",
  "cs", "sk", "hu", "sl", "hr", "sr", "bg", "el", "uk", "ru", "tr", "ar", "he", "fa", "hi", "zh-cn", "zh-tw", "ja", "ko", "vi", "id", "th",
];

/** Files say "spa", "es" or "es-ES" for the same language. */
export function sameLanguage(a: string | null | undefined, b: string | null | undefined): boolean {
  return !!a && !!b && short(a) === short(b);
}

function short(code: string): string {
  try {
    return Intl.getCanonicalLocales(code)[0].split("-")[0];
  } catch {
    return code.toLowerCase();
  }
}
