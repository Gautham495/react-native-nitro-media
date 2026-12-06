import type { HybridObject } from 'react-native-nitro-modules';

// =========================================================================
// Format matrix
// =========================================================================
// Image   in : whatever the OS decodes (JPEG, PNG, HEIC/HEIF, WebP, GIF first
//              frame, TIFF, AVIF on recent OS versions)
//         out: JPEG, PNG                         both platforms
//              WebP                              Android only (ImageIO has no
//                                                WebP encoder; iOS rejects it)
//
// Video   in : whatever the OS decodes (MP4, MOV, 3GP, WebM/MKV on Android)
//         out: MP4 (H.264 / HEVC)                both platforms, same options
//              MOV (H.264 / HEVC)                iOS only
//
// Audio   in : whatever the OS decodes (AAC, MP3, WAV, FLAC, ALAC, Opus*)
//         out: AAC in .m4a                       both platforms
//              MP3 (LAME, LGPL)                  both platforms, opt-in build flag
// =========================================================================

// ---------- Shared ----------

export interface GpsInfo {
  /** Signed decimal degrees. Negative = south. */
  latitude: number;
  /** Signed decimal degrees. Negative = west. */
  longitude: number;
  /** Meters above sea level. Negative = below. */
  altitude?: number;
  /** UTC, ISO 8601 (`2026-10-05T14:30:00Z`), when the file carries one. */
  timestamp?: string;
}

// ---------- Probe results ----------

export interface ImageProbe {
  /** "jpeg" | "png" | "heic" | "heif" | "webp" | "gif" | "tiff" | "avif" | ... */
  format: string;
  /** Stored pixel width, before EXIF orientation is applied. */
  width: number;
  /** Stored pixel height, before EXIF orientation is applied. */
  height: number;
  /** EXIF orientation, 1..8. 1 = upright, 6 = rotate 90° clockwise to display. */
  orientation: number;
  hasAlpha: boolean;
  /** Bits per channel. Android reports 8 when it cannot tell. */
  bitDepth: number;
  /** Color profile name ("sRGB IEC61966-2.1", "Display P3"). "" when unknown. */
  colorSpace: string;
  /** Bytes. */
  fileSize: number;
  make?: string;
  model?: string;
  lens?: string;
  iso?: number;
  /** Exposure time in seconds (0.00625 = 1/160 s). */
  shutterSpeed?: number;
  /** f-number (2.8 = f/2.8). */
  aperture?: number;
  /** Millimeters. */
  focalLength?: number;
  /** EXIF DateTimeOriginal exactly as stored: `YYYY:MM:DD HH:MM:SS`, local time. */
  dateTaken?: string;
  gps?: GpsInfo;
}

export interface VideoProbe {
  /** File extension, lowercased: "mp4", "mov", ... */
  container: string;
  /** "h264" | "hevc" | "vp9" | "av1" | ... */
  codec: string;
  /** Display width, with the rotation flag applied. */
  width: number;
  /** Display height, with the rotation flag applied. */
  height: number;
  /** Rotation flag stored in the file: 0, 90, 180 or 270. */
  rotation: number;
  /** Seconds. */
  duration: number;
  /** Bits per second, whole file on Android, video track on iOS. */
  bitrate: number;
  /** Frames per second, measured from the first seconds of the video track. */
  fps: number;
  /**
   * True when frame spacing in the first seconds is irregular. Informational:
   * compression still runs, but see README "Variable frame rate".
   */
  isVariableFrameRate: boolean;
  hasAudio: boolean;
  audioCodec?: string;
  audioChannels?: number;
  audioSampleRate?: number;
  /** Bits per second. */
  audioBitrate?: number;
  /** Bytes. */
  fileSize: number;
  /** Creation date as ISO 8601 when the container carries one. */
  dateTaken?: string;
  make?: string;
  model?: string;
  gps?: GpsInfo;
}

export interface AudioProbe {
  /** "aac" | "mp3" | "opus" | "pcm" | "flac" | "alac" | ... */
  codec: string;
  /** File extension, lowercased: "m4a", "mp3", "wav", ... */
  container: string;
  /** Seconds. */
  duration: number;
  /** Bits per second. */
  bitrate: number;
  sampleRate: number;
  channels: number;
  /** Bytes. */
  fileSize: number;
  title?: string;
  artist?: string;
  album?: string;
}

// ---------- Compress options ----------

export type VideoCodec = 'h264' | 'hevc';

export type VideoContainer = 'mp4' | 'mov';

export interface VideoCompressOptions {
  /** Default: 'h264'. Falls back to H.264 when the device cannot encode HEVC. */
  codec?: VideoCodec;
  /** Default: 'mp4'. 'mov' works on iOS only; Android rejects it. */
  container?: VideoContainer;
  /** Longest edge of the output, in pixels. Never upscales. */
  maxDimension?: number;
  /**
   * Target average video bitrate, bits per second. When omitted, a default
   * is derived from the output size and frame rate, capped at the source's.
   */
  bitrate?: number;
  /** Maximum output frame rate. Only ever lowers the source rate. */
  fps?: number;
  /** Default: true. */
  keepAudio?: boolean;
  /** AAC bitrate of the audio track, bits per second. Default: 128000. */
  audioBitrate?: number;
}

export type AudioCodec = 'aac' | 'mp3';

export interface AudioCompressOptions {
  /** Default: 'aac' (written as .m4a). 'mp3' needs the opt-in build flag. */
  codec?: AudioCodec;
  /**
   * Bits per second. Default: 128000, or the source bitrate when that is lower.
   * Snapped to the nearest rate the encoder supports.
   */
  bitrate?: number;
  /** Default: source rate, snapped to a rate the codec supports (max 48000). */
  sampleRate?: number;
  /** 1 or 2. Default: source channels (more than 2 is mixed down to 2). */
  channels?: number;
}

export type ImageFormat = 'jpeg' | 'png' | 'webp';

export interface ImageCompressOptions {
  /** Default: 'jpeg'. 'webp' is Android only. */
  format?: ImageFormat;
  /** 0..100. Default: 80. Ignored for PNG. */
  quality?: number;
  /** Longest edge of the output, in pixels. Never upscales. */
  maxDimension?: number;
  /** Copy EXIF/GPS into the output. Default: true. */
  preserveMetadata?: boolean;
  /** Drop GPS while keeping the rest. Default: false. */
  stripGps?: boolean;
}

// ---------- Compress result ----------

export interface CompressResult {
  /** `file://` URL of the output file. */
  uri: string;
  /** Bytes. */
  fileSize: number;
  /** Wall-clock milliseconds spent. */
  elapsedMs: number;
}

// ---------- Metadata write ----------

export interface WritableImageMetadata {
  /** EXIF orientation, 1..8. */
  orientation?: number;
  make?: string;
  model?: string;
  lens?: string;
  iso?: number;
  shutterSpeed?: number;
  aperture?: number;
  focalLength?: number;
  /** `YYYY:MM:DD HH:MM:SS`, the same shape `ImageProbe.dateTaken` returns. */
  dateTaken?: string;
  gps?: GpsInfo;
}

// ---------- HybridObject ----------
//
// Every call is file in, file out, and async. Results are plain structs.
// One video compression and one audio compression can run at a time; the
// cancel methods stop the one that is running.
export interface Media extends HybridObject<{
  ios: 'swift';
  android: 'kotlin';
}> {
  /**
   * False unless the app was built with the MP3 option switched on.
   * MP3 uses LAME (LGPL) and is left out of the build by default.
   */
  readonly isMp3EncoderAvailable: boolean;

  probeImage(uri: string): Promise<ImageProbe>;
  probeVideo(uri: string): Promise<VideoProbe>;
  probeAudio(uri: string): Promise<AudioProbe>;

  compressImage(
    inputUri: string,
    outputUri: string,
    options: ImageCompressOptions
  ): Promise<CompressResult>;

  compressVideo(
    inputUri: string,
    outputUri: string,
    options: VideoCompressOptions,
    onProgress?: (fraction: number) => void
  ): Promise<CompressResult>;

  compressAudio(
    inputUri: string,
    outputUri: string,
    options: AudioCompressOptions,
    onProgress?: (fraction: number) => void
  ): Promise<CompressResult>;

  /**
   * Updates EXIF in place. Only the fields you pass are changed.
   * JPEG, PNG and WebP on Android; whatever ImageIO can write on iOS.
   */
  writeImageMetadata(
    uri: string,
    metadata: WritableImageMetadata
  ): Promise<void>;

  /** Returns true when a running video compression was told to stop. */
  cancelCurrentVideoCompress(): boolean;
  /** Returns true when a running audio compression was told to stop. */
  cancelCurrentAudioCompress(): boolean;
}
