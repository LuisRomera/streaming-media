import type { MediaStream, Playback } from "../../frontend/src/lib/types";

const TV_VIDEO = new Set(["h264", "hevc", "vp9", "vp8", "mpeg2video", "mpeg4"]);
const TV_AUDIO = new Set(["aac", "ac3", "eac3", "mp3", "mp2", "opus", "flac", "vorbis", "pcm_s16le"]);
const TV_FILES = /\.(mp4|m4v|mov|mkv|webm|ts|m2ts|mts|mpg|mpeg|avi)$/i;

/**
 * Whether the file can be played as it is. The browsers of the TVs don't admit to most of what their
 * decoders can do, such as Matroska files or Dolby sound, so there it goes by the codecs. If it fails
 * the player asks for a conversion.
 */
export function playsDirectly(info: Playback, audio: MediaStream | undefined, probe: Pick<HTMLVideoElement, "canPlayType">, tv: boolean): boolean {
  if (probe.canPlayType(info.mime) !== "") return true;
  if (!tv || !info.video || !TV_FILES.test(info.name)) return false;
  const video = TV_VIDEO.has(info.video.codec) || (info.video.codec === "av1" && probe.canPlayType('video/mp4; codecs="av01.0.12M.08"') !== "");
  return video && (!audio || TV_AUDIO.has(audio.codec));
}
