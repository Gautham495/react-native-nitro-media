<a href="https://gauthamvijay.com">
  <picture>
    <img alt="react-native-nitro-media" src="./docs/img/banner.png" />
  </picture>
</a>

# react-native-nitro-media

Probe, compress and write metadata for images, video and audio in
React Native. Nitro-backed. iOS + Android. File in, file out, using
the hardware encoders already on the device.

> **Status:** Android builds and the example app launches. iOS has
> not been built yet and its Swift has not been through a compiler.
> See [Status by platform](#status-by-platform).

## 🎥 Demo

<table>
  <tr>
    <th align="center">🍏 iOS Demo</th>
    <th align="center">🤖 Android Demo</th>
  </tr>
  <tr>
    <td align="center">
    <img src="./docs/img/iOS.png" width="300" alt="Demo image" />
    </td>
     <td align="center">
    <img src="./docs/img/android.png" width="300" alt="Demo image" />
    </td>
  </tr>
</table>

## What it does

An app that records media and uploads it pays for every byte twice:
once on the user's connection and once in storage. Camera output is
far larger than it needs to be for playback.

`react-native-nitro-media` sits between capture and upload:

```
camera / picker  ──file──▶  nitro-media (probe + compress)  ──file──▶  your uploader
```

- **probe** reads what a file is: size, codec, bitrate, frame rate,
  orientation, EXIF, GPS.
- **compress** writes a smaller file with the size, bitrate and
  frame rate you ask for.
- **writeMetadata** puts EXIF back on an image after another tool
  stripped it.

It does not capture, crop, trim or upload.

## Formats

| Kind      | Input                                                         | Output                                                                      |
| --------- | ------------------------------------------------------------- | --------------------------------------------------------------------------- |
| **Image** | whatever the OS decodes (JPEG, PNG, HEIC, WebP, ...)          | JPEG, PNG. WebP on Android only.                                            |
| **Video** | whatever the OS decodes (MP4, MOV, ...)                       | MP4 with H.264 or HEVC. MOV on iOS only.                                    |
| **Audio** | whatever the OS decodes, including the sound track of a video | AAC in `.m4a`. MP3 only when switched on ([MP3 is opt-in](#mp3-is-opt-in)). |

There is no WAV output: it would make files larger.

## Status by platform

| Platform    | Probe  | Compress | Notes                                                                                      |
| ----------- | ------ | -------- | ------------------------------------------------------------------------------------------ |
| **Android** | 3 of 3 | 3 of 3   | Builds; example app launches. Media3 Transformer for video and AAC, hardware codecs.       |
| **iOS**     | 3 of 3 | 3 of 3   | Not yet built or run. AVAssetReader + AVAssetWriter for video and AAC, ImageIO for images. |

What was checked without a device, and how, is in [AUDIT.md](AUDIT.md).

## Install

```bash
yarn add react-native-nitro-media react-native-nitro-modules@0.37.2
cd ios && pod install
```

Requires:

- React Native with the New Architecture (built against 0.88)
- `react-native-nitro-modules` **0.37.2** exactly (Nitro 1.0 changes
  `nitro.json` and autolinking and is not supported yet)
- iOS 15.1 or newer, Xcode 16.4 or newer
- Android `minSdkVersion` 24 or higher, NDK 27 or newer

Working from this repo instead of npm, generate the native bindings
once before building: `npm install && npm run specs`.

## Quick start

### Look at a file

```typescript
import { Media } from 'react-native-nitro-media';

const photo = await Media.image.probe(uri); // size, orientation, EXIF, GPS
const clip = await Media.video.probe(uri); // codec, size, fps, bitrate, audio track
const voice = await Media.audio.probe(uri); // codec, bitrate, sample rate, channels
```

### Compress a video before upload

```typescript
const result = await Media.video.compress(
  uri,
  'out.mp4',
  { codec: 'h264', maxDimension: 1280, bitrate: 2_000_000, fps: 30 },
  (fraction) => setProgress(fraction)
);
// { uri: 'file://...', fileSize, elapsedMs }

await upload(result.uri);
```

`Media.video.cancel()` stops it; the promise rejects and no partial
file is left behind.

### Compress an image

```typescript
await Media.image.compress(uri, 'out.jpg', {
  quality: 80, // 0..100
  maxDimension: 1920,
  stripGps: true,
});
```

The output is always upright: EXIF orientation is applied to the
pixels and the file is tagged orientation 1.

### Compress audio

```typescript
await Media.audio.compress(uri, 'out.m4a', {
  codec: 'aac',
  bitrate: 64_000,
  channels: 1,
});
```

The input can be a video file; its sound track is used.

### Put EXIF back after a crop

```typescript
const before = await Media.image.probe(original);
// ... a crop tool strips the metadata ...
await Media.image.writeMetadata(cropped, {
  dateTaken: before.dateTaken,
  gps: before.gps,
});
```

## API

```typescript
Media.image.probe(uri)
Media.image.compress(input, output, options?)
Media.image.writeMetadata(uri, metadata)

Media.video.probe(uri)
Media.video.compress(input, output, options?, onProgress?)
Media.video.cancel()

Media.audio.probe(uri)
Media.audio.compress(input, output, options?, onProgress?)
Media.audio.cancel()
Media.audio.isMp3Available
```

**Paths.** Inputs and outputs take `file://` URLs, absolute paths, or
a path relative to the app's Documents (iOS) / files (Android)
directory. Android inputs may also be `content://` URIs. The output
must be a different file from the input; an existing output file is
replaced. `CompressResult.uri` is a `file://` URL.

**One job per kind.** One video compression and one audio compression
can run at a time. Starting a second one rejects.

### Image options

| Option                         | iOS                                       | Android                                |
| ------------------------------ | ----------------------------------------- | -------------------------------------- |
| `format: 'jpeg' \| 'png'`      | yes                                       | yes                                    |
| `format: 'webp'`               | **rejected**: ImageIO has no WebP encoder | yes                                    |
| `quality` (0..100, default 80) | yes                                       | yes                                    |
| `maxDimension`                 | yes                                       | yes                                    |
| `preserveMetadata`, `stripGps` | yes                                       | yes (a fixed list of common EXIF tags) |

### Video options

| Option             | iOS                                          | Android                  |
| ------------------ | -------------------------------------------- | ------------------------ |
| `codec`            | yes; HEVC falls back to H.264 if unavailable | yes; same fallback       |
| `container: 'mov'` | yes                                          | **rejected**             |
| `maxDimension`     | exact (long edge, never upscales)            | exact                    |
| `bitrate`          | yes                                          | yes                      |
| `fps`              | yes (only lowers)                            | yes (only lowers)        |
| `keepAudio`        | yes                                          | yes                      |
| `audioBitrate`     | yes (default 128 kbit/s)                     | yes (default 128 kbit/s) |

When `bitrate` is omitted a default is derived from the output size
and frame rate, never above the source bitrate. On iOS, rotation is
baked into the frames, output is constant frame rate and SDR, and
creation date, location and camera make/model are carried over.

### Audio options

| Option                              | iOS                   | Android                 |
| ----------------------------------- | --------------------- | ----------------------- |
| `codec: 'aac'` (.m4a)               | yes, AVAssetWriter    | yes, Media3 Transformer |
| `codec: 'mp3'`                      | only when switched on | only when switched on   |
| `bitrate`, `sampleRate`, `channels` | yes                   | yes                     |

Default bitrate is 128 kbit/s, or the source bitrate when that is
lower. Sample rates snap to the nearest of 8, 11.025, 12, 16, 22.05,
24, 32, 44.1, 48 kHz.

### Metadata write

Image only. Changes only the fields you pass. iOS first tries ImageIO's lossless
metadata rewrite and re-encodes once only if that is refused. Android writes JPEG,
PNG and WebP (an ExifInterface limit) and needs a real file path, not `content://`.

## MP3 is opt-in

The MP3 format is patent-free. The encoder is the issue: neither OS
ships one, and LAME, the one this library can use, is LGPL.

**A default build contains no LAME and no LGPL code.** Nothing of it
is downloaded, compiled, linked or packaged. `codec: 'mp3'` rejects
with a message saying how to switch it on, and
`Media.audio.isMp3Available` is `false`.

To switch it on:

```ruby
# iOS: ios/Podfile, above the target block, then `pod install`
$NitroMediaEnableMp3 = true
```

```properties
# Android: android/gradle.properties, then rebuild
NitroMedia_enableMp3=true
```

That adds the `LAME-xcframework` pod on iOS and builds LAME 3.100
from `cpp/lame` as its own shared library on Android. Your app then
distributes LGPL code and takes on its conditions: say that the app
uses LAME, include its licence text, and keep it a separately
replaceable library (both platforms are set up that way).

This is a description of the setup, not legal advice.

## What it does NOT do

- **Capture.** Use `react-native-vision-camera` or `expo-camera`.
- **Crop, trim or edit.** No UI of any kind.
- **Upload.** It hands you a file; sending it is yours.
- **Write video or audio tags.** Metadata write is image only.
- **Decide for you.** No "auto" mode. You pass the size and bitrate.
- **WAV, GIF or animated output.**

## Known limits

- HDR video: iOS output is always converted to SDR (Rec. 709). On
  Android, asking for H.264 from an HDR source can fail or be
  switched to HEVC by Media3's fallback.
- Variable frame rate on Android: `VideoProbe.isVariableFrameRate` is measured from the first seconds of the file and is informational. On Android, Media3 Transformer 1.11.1 can stall on VFR video with long gaps between frames ([androidx/media#3357](https://github.com/androidx/media/issues/3357)). When that happens the compression rejects with a message that names this cause rather than hanging.
- Android image `bitDepth` is always reported as 8.
- Android video probe has no camera make/model.
- Android `writeMetadata` needs a real file path, not `content://`.

## Example app

`example/` is one screen: choose a file, run a job, read the
before/after table. It ships four sample files (photo and video,
each with and without GPS) so nothing has to be copied to the device.

```bash
npm install react-native-image-picker react-native-blob-util react-native-safe-area-context
```

Setup and what to look for: [example/README.md](example/README.md).

## Roadmap

- Build and verify iOS.
- Verify on physical devices: a portrait clip, a 4K HDR iPhone clip,
  a long recording, a low-end Android phone.
- Expo config plugin.
- Nitro 1.0 support.

## Reference material

- iOS: [`AVAssetWriter`](https://developer.apple.com/documentation/avfoundation/avassetwriter)
- iOS: [Image I/O](https://developer.apple.com/documentation/imageio)
- Android: [Media3 Transformer](https://developer.android.com/media/media3/transformer)
- Android: [`ExifInterface`](https://developer.android.com/reference/androidx/exifinterface/media/ExifInterface)
- LAME: [lame.sourceforge.io](https://lame.sourceforge.io)
- Nitro: [nitro.margelo.com](https://nitro.margelo.com)

Build notes for the first run are in [BUILD_NOTES.md](BUILD_NOTES.md).

## 🪪 License

MIT © [**Gautham Vijayan**](https://gauthamvijay.com)

LAME, when switched on, is LGPL; see [MP3 is opt-in](#mp3-is-opt-in).

---

Made with ❤️ and [**Nitro Modules**](https://nitro.margelo.com)
