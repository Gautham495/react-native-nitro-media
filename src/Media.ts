import { NitroModules } from 'react-native-nitro-modules';
import type {
  AudioCompressOptions,
  AudioProbe,
  CompressResult,
  ImageCompressOptions,
  ImageProbe,
  Media as MediaSpec,
  VideoCompressOptions,
  VideoProbe,
  WritableImageMetadata,
} from './specs/Media.nitro';

/** The raw HybridObject. `Media` below is a thin grouping over it. */
export const NativeMedia = NitroModules.createHybridObject<MediaSpec>('Media');

type ProgressCallback = (fraction: number) => void;

/**
 * `Media.image`, `Media.video`, `Media.audio`: the same native calls as
 * `NativeMedia`, grouped by media kind. `options` may be omitted.
 */
export const Media = {
  image: {
    probe: (uri: string): Promise<ImageProbe> => NativeMedia.probeImage(uri),
    compress: (
      inputUri: string,
      outputUri: string,
      options: ImageCompressOptions = {}
    ): Promise<CompressResult> =>
      NativeMedia.compressImage(inputUri, outputUri, options),
    writeMetadata: (
      uri: string,
      metadata: WritableImageMetadata
    ): Promise<void> => NativeMedia.writeImageMetadata(uri, metadata),
  },
  video: {
    probe: (uri: string): Promise<VideoProbe> => NativeMedia.probeVideo(uri),
    compress: (
      inputUri: string,
      outputUri: string,
      options: VideoCompressOptions = {},
      onProgress?: ProgressCallback
    ): Promise<CompressResult> =>
      NativeMedia.compressVideo(inputUri, outputUri, options, onProgress),
    cancel: (): boolean => NativeMedia.cancelCurrentVideoCompress(),
  },
  audio: {
    /** False unless the app was built with the MP3 (LAME) option switched on. */
    get isMp3Available(): boolean {
      return NativeMedia.isMp3EncoderAvailable;
    },
    probe: (uri: string): Promise<AudioProbe> => NativeMedia.probeAudio(uri),
    compress: (
      inputUri: string,
      outputUri: string,
      options: AudioCompressOptions = {},
      onProgress?: ProgressCallback
    ): Promise<CompressResult> =>
      NativeMedia.compressAudio(inputUri, outputUri, options, onProgress),
    cancel: (): boolean => NativeMedia.cancelCurrentAudioCompress(),
  },
} as const;
