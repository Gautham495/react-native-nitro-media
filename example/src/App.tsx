import React, { useRef, useState } from 'react';
import {
  ActivityIndicator,
  Image,
  Platform,
  Pressable,
  ScrollView,
  StatusBar,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { launchImageLibrary } from 'react-native-image-picker';
import { config, fs } from 'react-native-blob-util';
import {
  SafeAreaProvider,
  useSafeAreaInsets,
} from 'react-native-safe-area-context';
import {
  Check,
  ChevronRight,
  CircleAlert,
  Download,
  FileImage,
  Film,
  Images,
  MapPin,
  MapPinOff,
  Minimize2,
  Music,
  Video,
  X,
} from 'lucide-react-native';
import type { LucideIcon } from 'lucide-react-native';
import { Media } from 'react-native-nitro-media';
import type { GpsInfo } from 'react-native-nitro-media';

// Test screen for react-native-nitro-media.
//
// Choose a file (one of the four samples, or your own from the library),
// then run a job. The file is probed, compressed, and the output is probed
// again, so the table shows before and after side by side.
//
// Outputs are written with relative names, which land in the app's
// Documents directory on iOS and its files directory on Android.

type Kind = 'image' | 'video';

type Sample = {
  id: string;
  kind: Kind;
  title: string;
  detail: string;
  fileName: string;
  icon: LucideIcon;
  hasGps: boolean;
  // A web address, or a file bundled with the app (served by Metro in a debug build).
  source: { url: string } | { asset: number };
};

// Photos: github.com/ianare/exif-samples (public EXIF test images).
// Video without GPS: test-videos.co.uk (Big Buck Bunny clip, no sound track).
// Video with GPS: ./samples/gps-video.mp4, generated for this example because
// no public phone clip with a location tag could be found. 8 s, 1080p, with
// sound, tagged +12.9716 +77.5946 (Bangalore).
const SAMPLES: Sample[] = [
  {
    id: 'photo-gps',
    icon: MapPin,
    hasGps: true,
    kind: 'image',
    title: 'Photo with GPS',
    detail: 'Nikon P6000, 640 × 480, 43.467 N 11.885 E',
    fileName: 'sample-photo-gps.jpg',
    source: {
      url: 'https://raw.githubusercontent.com/ianare/exif-samples/master/jpg/gps/DSCN0010.jpg',
    },
  },
  {
    id: 'photo-plain',
    icon: FileImage,
    hasGps: false,
    kind: 'image',
    title: 'Photo without GPS',
    detail: 'Canon 40D, small, EXIF but no location',
    fileName: 'sample-photo-plain.jpg',
    source: {
      url: 'https://raw.githubusercontent.com/ianare/exif-samples/master/jpg/Canon_40D.jpg',
    },
  },
  {
    id: 'video-gps',
    icon: MapPin,
    hasGps: true,
    kind: 'video',
    title: 'Video with GPS',
    detail: 'Bundled test pattern, 1080p, 8 s, with sound',
    fileName: 'sample-video-gps.mp4',
    source: { asset: require('./samples/gps-video.mp4') },
  },
  {
    id: 'video-plain',
    icon: Film,
    hasGps: false,
    kind: 'video',
    title: 'Video without GPS',
    detail: 'Big Buck Bunny, 1080p, 10 s, no sound',
    fileName: 'sample-video-plain.mp4',
    source: {
      url: 'https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/1080/Big_Buck_Bunny_1080_10s_5MB.mp4',
    },
  },
];

type Chosen = { kind: Kind; uri: string; name: string; hasAudio: boolean };

type Line = { label: string; before: string; after: string };

type Job = {
  id: string;
  kind: Kind;
  title: string;
  detail: string;
  icon: LucideIcon;
  needsMp3?: boolean;
  needsAudio?: boolean;
  run: (
    input: string,
    onProgress: (fraction: number) => void
  ) => Promise<Line[]>;
};

const mp3Available = Media.audio.isMp3Available;

// ---------- formatting ----------

function size(bytes: number): string {
  if (bytes >= 1_000_000) {
    return `${(bytes / 1_000_000).toFixed(2)} MB`;
  }
  return `${(bytes / 1000).toFixed(0)} kB`;
}

function gps(value: GpsInfo | undefined): string {
  if (!value) {
    return 'none';
  }
  return `${value.latitude.toFixed(4)}, ${value.longitude.toFixed(4)}`;
}

function kbps(bitsPerSecond: number | undefined): string {
  return bitsPerSecond
    ? `${Math.round(bitsPerSecond / 1000)} kbit/s`
    : 'unknown';
}

function saved(before: number, after: number): string {
  if (before <= 0) {
    return '';
  }
  return `${(100 - (after / before) * 100).toFixed(0)} % smaller`;
}

// Native errors arrive with a class name and a stack trace attached.
// Only the first line, without the class name, is worth showing.
function readable(error: unknown): string {
  const firstLine = String(error).split('\n')[0] ?? '';
  return firstLine
    .replace(/^Error: /, '')
    .replace(/^[\w.$]+(Exception|Error)[\w$]*: /, '');
}

// Whether a file has a sound track. Images never do.
async function soundTrack(kind: Kind, uri: string): Promise<boolean> {
  if (kind === 'image') {
    return false;
  }
  const probe = await Media.video.probe(uri);
  return probe.hasAudio;
}

// ---------- getting a file onto the device ----------

async function download(url: string, fileName: string): Promise<string> {
  const response = await config({
    path: `${fs.dirs.DocumentDir}/${fileName}`,
  }).fetch('GET', url);
  if (!response.ok) {
    await response.flush();
    throw new Error(`Download failed with status ${response.status}: ${url}`);
  }
  return `file://${response.path()}`;
}

async function fetchSample(sample: Sample): Promise<string> {
  if ('url' in sample.source) {
    return download(sample.source.url, sample.fileName);
  }
  // A bundled file. In a debug build Metro serves it over http, so it is
  // downloaded like the others. In an iOS release build it is already a file.
  const uri = Image.resolveAssetSource(sample.source.asset)?.uri;
  if (!uri) {
    throw new Error(
      'The bundled sample video could not be found. Copy the samples folder next to App.tsx.'
    );
  }
  if (uri.startsWith('http')) {
    return download(uri, sample.fileName);
  }
  if (uri.startsWith('file://')) {
    return uri;
  }
  throw new Error(
    'The bundled sample video needs a debug build (it is loaded through Metro).'
  );
}

// ---------- jobs ----------

async function imageJob(
  input: string,
  output: string,
  stripGps: boolean
): Promise<Line[]> {
  const before = await Media.image.probe(input);
  const result = await Media.image.compress(input, output, {
    format: 'jpeg',
    quality: 70,
    maxDimension: 1920,
    stripGps,
  });
  const after = await Media.image.probe(result.uri);
  return [
    {
      label: 'Size',
      before: size(before.fileSize),
      after: `${size(after.fileSize)}  (${saved(before.fileSize, after.fileSize)})`,
    },
    {
      label: 'Pixels',
      before: `${before.width} × ${before.height}`,
      after: `${after.width} × ${after.height}`,
    },
    {
      label: 'Orientation',
      before: String(before.orientation),
      after: String(after.orientation),
    },
    { label: 'GPS', before: gps(before.gps), after: gps(after.gps) },
    {
      label: 'Camera',
      before: before.model ?? 'none',
      after: after.model ?? 'none',
    },
    {
      label: 'Taken',
      before: before.dateTaken ?? 'none',
      after: after.dateTaken ?? 'none',
    },
    { label: 'Time', before: '', after: `${result.elapsedMs.toFixed(0)} ms` },
  ];
}

async function videoJob(
  input: string,
  output: string,
  codec: 'h264' | 'hevc',
  maxDimension: number,
  bitrate: number,
  onProgress: (fraction: number) => void
): Promise<Line[]> {
  const before = await Media.video.probe(input);
  const result = await Media.video.compress(
    input,
    output,
    {
      codec,
      container: 'mp4',
      maxDimension,
      bitrate,
      fps: 30,
      audioBitrate: 96_000,
    },
    onProgress
  );
  const after = await Media.video.probe(result.uri);
  return [
    {
      label: 'Size',
      before: size(before.fileSize),
      after: `${size(after.fileSize)}  (${saved(before.fileSize, after.fileSize)})`,
    },
    { label: 'Codec', before: before.codec, after: after.codec },
    {
      label: 'Pixels',
      before: `${before.width} × ${before.height}`,
      after: `${after.width} × ${after.height}`,
    },
    {
      label: 'Frame rate',
      before: before.fps.toFixed(2),
      after: after.fps.toFixed(2),
    },
    {
      label: 'Bitrate',
      before: kbps(before.bitrate),
      after: kbps(after.bitrate),
    },
    {
      label: 'Audio',
      before: before.audioCodec ?? 'none',
      after: after.audioCodec ?? 'none',
    },
    { label: 'GPS', before: gps(before.gps), after: gps(after.gps) },
    {
      label: 'Time',
      before: '',
      after: `${(result.elapsedMs / 1000).toFixed(1)} s`,
    },
  ];
}

async function audioJob(
  input: string,
  output: string,
  codec: 'aac' | 'mp3',
  onProgress: (fraction: number) => void
): Promise<Line[]> {
  const before = await Media.audio.probe(input);
  const result = await Media.audio.compress(
    input,
    output,
    { codec, bitrate: 64_000, sampleRate: 44_100, channels: 1 },
    onProgress
  );
  const after = await Media.audio.probe(result.uri);
  return [
    { label: 'Output size', before: '', after: size(after.fileSize) },
    { label: 'Codec', before: before.codec, after: after.codec },
    {
      label: 'Bitrate',
      before: kbps(before.bitrate),
      after: kbps(after.bitrate),
    },
    {
      label: 'Sample rate',
      before: `${before.sampleRate} Hz`,
      after: `${after.sampleRate} Hz`,
    },
    {
      label: 'Channels',
      before: String(before.channels),
      after: String(after.channels),
    },
    {
      label: 'Duration',
      before: `${before.duration.toFixed(1)} s`,
      after: `${after.duration.toFixed(1)} s`,
    },
    {
      label: 'Time',
      before: '',
      after: `${(result.elapsedMs / 1000).toFixed(1)} s`,
    },
  ];
}

const JOBS: Job[] = [
  {
    id: 'image-jpeg',
    icon: Minimize2,
    kind: 'image',
    title: 'Compress to JPEG',
    detail: 'Quality 70, long edge 1920, metadata kept',
    run: (input) => imageJob(input, 'out-photo.jpg', false),
  },
  {
    id: 'image-nogps',
    icon: MapPinOff,
    kind: 'image',
    title: 'Compress and remove GPS',
    detail: 'Same, with the location dropped',
    run: (input) => imageJob(input, 'out-photo-nogps.jpg', true),
  },
  {
    id: 'video-h264',
    icon: Film,
    kind: 'video',
    title: 'Video to H.264 720p',
    detail: '2 Mbit/s, 30 fps',
    run: (input, onProgress) =>
      videoJob(input, 'out-h264.mp4', 'h264', 1280, 2_000_000, onProgress),
  },
  {
    id: 'video-hevc',
    icon: Film,
    kind: 'video',
    title: 'Video to HEVC 1080p',
    detail: '3 Mbit/s, 30 fps',
    run: (input, onProgress) =>
      videoJob(input, 'out-hevc.mp4', 'hevc', 1920, 3_000_000, onProgress),
  },
  {
    id: 'audio-aac',
    needsAudio: true,
    icon: Music,
    kind: 'video',
    title: 'Sound track to AAC',
    detail: '64 kbit/s mono .m4a',
    run: (input, onProgress) =>
      audioJob(input, 'out-audio.m4a', 'aac', onProgress),
  },
  {
    id: 'audio-mp3',
    needsAudio: true,
    icon: Music,
    kind: 'video',
    title: 'Sound track to MP3',
    detail: mp3Available
      ? '64 kbit/s mono .mp3'
      : 'Not in this build (MP3 is opt-in)',
    needsMp3: true,
    run: (input, onProgress) =>
      audioJob(input, 'out-audio.mp3', 'mp3', onProgress),
  },
];

// ---------- screen ----------

export default function App() {
  return (
    <SafeAreaProvider>
      <Screen />
    </SafeAreaProvider>
  );
}

function Screen() {
  const insets = useSafeAreaInsets();
  const [chosen, setChosen] = useState<Chosen | null>(null);
  const [chosenId, setChosenId] = useState<string | null>(null);
  const [message, setMessage] = useState('Choose a file.');
  const [failed, setFailed] = useState(false);
  const [progress, setProgress] = useState(0);
  const [busy, setBusy] = useState(false);
  const [lines, setLines] = useState<Line[]>([]);
  const [resultTitle, setResultTitle] = useState('');
  const running = useRef<string | null>(null);
  const [loadingId, setLoadingId] = useState<string | null>(null);
  const [runningId, setRunningId] = useState<string | null>(null);

  const say = (text: string, isError = false) => {
    setMessage(text);
    setFailed(isError);
  };

  const reset = () => {
    setLines([]);
    setResultTitle('');
    setProgress(0);
  };

  const loadSample = async (sample: Sample) => {
    if (busy) {
      return;
    }
    setBusy(true);
    setLoadingId(sample.id);
    reset();
    say(`Downloading "${sample.title}"...`);
    try {
      const uri = await fetchSample(sample);
      const hasAudio = await soundTrack(sample.kind, uri);
      setChosen({ kind: sample.kind, uri, name: sample.title, hasAudio });
      setChosenId(sample.id);
      say(`Ready: ${sample.title}`);
    } catch (error) {
      say(readable(error), true);
    } finally {
      setLoadingId(null);
      setBusy(false);
    }
  };

  const pick = async (kind: Kind) => {
    if (busy) {
      return;
    }
    const response = await launchImageLibrary({
      mediaType: kind === 'image' ? 'photo' : 'video',
      selectionLimit: 1,
    });
    if (response.didCancel) {
      return;
    }
    const asset = response.assets?.[0];
    if (response.errorCode || !asset?.uri) {
      say(
        `Picker: ${response.errorMessage ?? response.errorCode ?? 'no file returned'}`,
        true
      );
      return;
    }
    reset();
    try {
      const hasAudio = await soundTrack(kind, asset.uri);
      setChosen({
        kind,
        uri: asset.uri,
        name: asset.fileName ?? 'file from library',
        hasAudio,
      });
      setChosenId(`library-${kind}`);
      say(`Ready: ${asset.fileName ?? 'file from library'}`);
    } catch (error) {
      say(readable(error), true);
    }
  };

  const start = async (job: Job) => {
    if (!chosen || busy) {
      return;
    }
    setBusy(true);
    reset();
    say(`${job.title}...`);
    running.current = job.id;
    setRunningId(job.id);
    try {
      const output = await job.run(chosen.uri, setProgress);
      setLines(output);
      setResultTitle(job.title);
      setProgress(1);
      say(`${job.title}: done`);
    } catch (error) {
      say(`${job.title}: ${readable(error)}`, true);
    } finally {
      running.current = null;
      setRunningId(null);
      setBusy(false);
    }
  };

  const cancel = () => {
    const id = running.current;
    if (id?.startsWith('video')) {
      Media.video.cancel();
    } else if (id?.startsWith('audio')) {
      Media.audio.cancel();
    }
  };

  return (
    <View style={[styles.screen, { paddingTop: insets.top }]}>
      <StatusBar barStyle="dark-content" backgroundColor="#ffffff" />
      <ScrollView contentContainerStyle={{ paddingBottom: insets.bottom + 32 }}>
        <Text style={styles.title}>nitro-media</Text>
        <Text style={styles.subtitle}>
          {Platform.OS === 'ios' ? 'iOS' : 'Android'} · MP3 encoder{' '}
          {mp3Available ? 'on' : 'off'}
        </Text>

        <Header text="1. Choose a file" />
        <View style={styles.group}>
          {SAMPLES.map((sample) => (
            <Row
              key={sample.id}
              title={sample.title}
              detail={sample.detail}
              icon={sample.icon}
              tint={sample.hasGps ? GREEN : BLUE}
              state={
                loadingId === sample.id
                  ? 'loading'
                  : chosenId === sample.id
                    ? 'chosen'
                    : 'download'
              }
              disabled={busy}
              onPress={() => loadSample(sample)}
            />
          ))}
          <Row
            title="Photo from library"
            detail="Your own photo"
            icon={Images}
            tint={BLUE}
            state={chosenId === 'library-image' ? 'chosen' : 'open'}
            disabled={busy}
            onPress={() => pick('image')}
          />
          <Row
            title="Video from library"
            detail="Your own video"
            icon={Video}
            tint={BLUE}
            state={chosenId === 'library-video' ? 'chosen' : 'open'}
            disabled={busy}
            onPress={() => pick('video')}
            last
          />
        </View>

        <Header text="2. Run" />
        <View style={styles.group}>
          {JOBS.map((job, index) => (
            <Row
              key={job.id}
              title={job.title}
              detail={
                job.needsAudio && chosen?.kind === 'video' && !chosen.hasAudio
                  ? 'This video has no sound track'
                  : job.detail
              }
              icon={job.icon}
              tint={ORANGE}
              state={runningId === job.id ? 'loading' : 'open'}
              disabled={
                busy ||
                chosen?.kind !== job.kind ||
                (job.needsMp3 === true && !mp3Available) ||
                (job.needsAudio === true && !chosen.hasAudio)
              }
              onPress={() => start(job)}
              last={index === JOBS.length - 1}
            />
          ))}
        </View>

        <Header text="Status" />
        <View style={styles.group}>
          <View style={styles.statusBox}>
            <View style={styles.statusLine}>
              {loadingId || runningId ? (
                <ActivityIndicator size="small" color={INK} />
              ) : null}
              {failed ? <CircleAlert size={18} color={RED} /> : null}
              <Text
                style={[styles.status, failed ? styles.statusFailed : null]}
                selectable
              >
                {message}
              </Text>
            </View>
            <View style={styles.track}>
              <View
                style={[
                  styles.fill,
                  { width: `${Math.round(progress * 100)}%` },
                ]}
              />
            </View>
            {busy && running.current && !running.current.startsWith('image') ? (
              <Pressable onPress={cancel} hitSlop={8} style={styles.cancelRow}>
                <X size={16} color={RED} />
                <Text style={styles.cancel}>Cancel</Text>
              </Pressable>
            ) : null}
          </View>
        </View>

        {lines.length > 0 ? (
          <>
            <Header text={resultTitle} />
            <View style={styles.group}>
              <View style={styles.tableRow}>
                <Text style={[styles.cellLabel, styles.cellHead]} />
                <Text style={[styles.cell, styles.cellHead]}>Before</Text>
                <Text style={[styles.cell, styles.cellHead]}>After</Text>
              </View>
              {lines.map((line) => (
                <View key={line.label} style={styles.tableRow}>
                  <Text style={styles.cellLabel}>{line.label}</Text>
                  <Text style={styles.cell} selectable>
                    {line.before}
                  </Text>
                  <Text style={[styles.cell, styles.cellAfter]} selectable>
                    {line.after}
                  </Text>
                </View>
              ))}
            </View>
          </>
        ) : null}
      </ScrollView>
    </View>
  );
}

function Header(props: { text: string }) {
  return <Text style={styles.header}>{props.text.toUpperCase()}</Text>;
}

type RowState = 'download' | 'open' | 'chosen' | 'loading';

function Row(props: {
  title: string;
  detail: string;
  icon: LucideIcon;
  tint: string;
  state: RowState;
  disabled: boolean;
  onPress: () => void;
  last?: boolean;
}) {
  const Icon = props.icon;
  // A row that is working stays at full strength while the others dim.
  const dim = props.disabled && props.state !== 'loading';
  return (
    <Pressable
      onPress={props.onPress}
      disabled={props.disabled}
      style={({ pressed }) => [
        styles.row,
        props.last ? null : styles.rowBorder,
        pressed ? styles.rowPressed : null,
      ]}
    >
      <View
        style={[
          styles.tile,
          { backgroundColor: dim ? '#f0f0f0' : `${props.tint}1f` },
        ]}
      >
        <Icon size={18} color={dim ? FAINT : props.tint} strokeWidth={2} />
      </View>
      <View style={styles.rowText}>
        <Text style={[styles.rowTitle, dim ? styles.dim : null]}>
          {props.title}
        </Text>
        <Text style={[styles.rowDetail, dim ? styles.dim : null]}>
          {props.state === 'loading' ? 'Working...' : props.detail}
        </Text>
      </View>
      <View style={styles.rowMark}>
        {props.state === 'loading' ? (
          <ActivityIndicator size="small" color={INK} />
        ) : null}
        {props.state === 'chosen' ? (
          <Check size={20} color={GREEN} strokeWidth={2.5} />
        ) : null}
        {props.state === 'download' ? (
          <Download size={18} color={dim ? FAINT : GREY} />
        ) : null}
        {props.state === 'open' ? (
          <ChevronRight size={20} color={dim ? FAINT : GREY} />
        ) : null}
      </View>
    </Pressable>
  );
}

const INK = '#111111';
const GREY = '#6b6b6b';
const LINE = '#dcdcdc';
const FAINT = '#b5b5b5';
const GREEN = '#1a8f4c';
const BLUE = '#2563c9';
const ORANGE = '#c2570c';
const RED = '#b00020';
const mono = Platform.select({ ios: 'Menlo', default: 'monospace' });

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: '#ffffff' },
  title: {
    color: INK,
    fontSize: 28,
    fontWeight: '700',
    paddingHorizontal: 20,
    marginTop: 12,
  },
  subtitle: { color: GREY, fontSize: 13, paddingHorizontal: 20, marginTop: 2 },
  header: {
    color: GREY,
    fontSize: 12,
    letterSpacing: 0.6,
    paddingHorizontal: 20,
    marginTop: 28,
    marginBottom: 6,
  },
  group: {
    borderTopWidth: StyleSheet.hairlineWidth,
    borderBottomWidth: StyleSheet.hairlineWidth,
    borderColor: LINE,
  },
  row: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingVertical: 11,
    paddingHorizontal: 20,
  },
  rowBorder: {
    borderBottomWidth: StyleSheet.hairlineWidth,
    borderBottomColor: LINE,
  },
  rowPressed: { backgroundColor: '#f2f2f2' },
  tile: {
    width: 32,
    height: 32,
    borderRadius: 8,
    alignItems: 'center',
    justifyContent: 'center',
    marginRight: 12,
  },
  rowText: { flex: 1 },
  rowTitle: { color: INK, fontSize: 16 },
  rowDetail: { color: GREY, fontSize: 13, marginTop: 1 },
  rowMark: { width: 28, alignItems: 'flex-end' },
  dim: { color: FAINT },
  statusBox: { paddingVertical: 12, paddingHorizontal: 20 },
  statusLine: { flexDirection: 'row', alignItems: 'center', gap: 8 },
  status: { color: INK, fontSize: 14, flex: 1 },
  statusFailed: { color: RED },
  track: { height: 2, backgroundColor: '#e6e6e6', marginTop: 10 },
  fill: { height: 2, backgroundColor: INK },
  cancelRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 4,
    marginTop: 12,
  },
  cancel: { color: RED, fontSize: 15 },
  tableRow: {
    flexDirection: 'row',
    paddingVertical: 7,
    paddingHorizontal: 20,
    borderBottomWidth: StyleSheet.hairlineWidth,
    borderBottomColor: LINE,
  },
  cellLabel: { width: 92, color: GREY, fontSize: 13 },
  cell: { flex: 1, color: INK, fontSize: 12, fontFamily: mono },
  cellHead: { color: GREY, fontSize: 12, fontFamily: undefined },
  cellAfter: { fontWeight: '600' },
});
