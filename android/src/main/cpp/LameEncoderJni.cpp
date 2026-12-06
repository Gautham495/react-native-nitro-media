// JNI bridge between com.margelo.nitro.media.LameEncoder (Kotlin) and LAME.
//
// One lame_t per Kotlin LameEncoder instance, carried as a jlong handle.
// There is no global state, so separate encoders are independent. A single
// encoder must still only be used from one thread at a time.

#include <jni.h>
#include <lame.h>

namespace {

inline lame_t toLame(jlong handle) {
  return reinterpret_cast<lame_t>(handle);
}

} // namespace

extern "C" {

JNIEXPORT jlong JNICALL
Java_com_margelo_nitro_media_LameEncoder_nativeCreate(JNIEnv*, jobject,
                                                      jint inSampleRate,
                                                      jint inChannels,
                                                      jint outSampleRate,
                                                      jint outChannels,
                                                      jint bitrateKbps,
                                                      jint quality) {
  lame_t lame = lame_init();
  if (lame == nullptr) {
    return 0;
  }
  lame_set_in_samplerate(lame, inSampleRate);
  lame_set_num_channels(lame, inChannels);
  lame_set_out_samplerate(lame, outSampleRate);
  lame_set_brate(lame, bitrateKbps); // kbit/s
  lame_set_quality(lame, quality);   // 0 = best/slowest ... 9 = worst/fastest
  // With two input channels and MONO mode, LAME downmixes for us.
  lame_set_mode(lame, (inChannels == 1 || outChannels == 1) ? MONO : JOINT_STEREO);
  // We write a plain CBR frame stream and never seek back to patch an
  // Info/Xing header, so do not reserve a frame for one.
  lame_set_bWriteVbrTag(lame, 0);

  if (lame_init_params(lame) < 0) {
    lame_close(lame);
    return 0;
  }
  return reinterpret_cast<jlong>(lame);
}

// `pcm` holds `frames` frames of 16-bit PCM: interleaved L/R when
// inChannels == 2, plain mono samples when inChannels == 1.
// Returns the number of MP3 bytes written into `out`, or a negative LAME error.
JNIEXPORT jint JNICALL
Java_com_margelo_nitro_media_LameEncoder_nativeEncode(JNIEnv* env, jobject,
                                                      jlong handle,
                                                      jshortArray pcm,
                                                      jint frames,
                                                      jint inChannels,
                                                      jbyteArray out) {
  lame_t lame = toLame(handle);
  if (lame == nullptr) {
    return -10;
  }
  const jsize pcmLength = env->GetArrayLength(pcm);
  const jsize outLength = env->GetArrayLength(out);
  if (frames < 0 || static_cast<jlong>(frames) * inChannels > pcmLength) {
    return -11;
  }

  jshort* pcmPtr = env->GetShortArrayElements(pcm, nullptr);
  jbyte* outPtr = env->GetByteArrayElements(out, nullptr);
  if (pcmPtr == nullptr || outPtr == nullptr) {
    if (pcmPtr != nullptr) env->ReleaseShortArrayElements(pcm, pcmPtr, JNI_ABORT);
    if (outPtr != nullptr) env->ReleaseByteArrayElements(out, outPtr, JNI_ABORT);
    return -12;
  }

  int written;
  if (inChannels == 2) {
    written = lame_encode_buffer_interleaved(lame, pcmPtr, frames,
                                             reinterpret_cast<unsigned char*>(outPtr), outLength);
  } else {
    written = lame_encode_buffer(lame, pcmPtr, nullptr, frames,
                                 reinterpret_cast<unsigned char*>(outPtr), outLength);
  }

  env->ReleaseShortArrayElements(pcm, pcmPtr, JNI_ABORT); // input only, nothing to copy back
  env->ReleaseByteArrayElements(out, outPtr, 0);
  return written;
}

JNIEXPORT jint JNICALL
Java_com_margelo_nitro_media_LameEncoder_nativeFlush(JNIEnv* env, jobject,
                                                     jlong handle,
                                                     jbyteArray out) {
  lame_t lame = toLame(handle);
  if (lame == nullptr) {
    return -10;
  }
  const jsize outLength = env->GetArrayLength(out);
  jbyte* outPtr = env->GetByteArrayElements(out, nullptr);
  if (outPtr == nullptr) {
    return -12;
  }
  const int written = lame_encode_flush(lame, reinterpret_cast<unsigned char*>(outPtr), outLength);
  env->ReleaseByteArrayElements(out, outPtr, 0);
  return written;
}

JNIEXPORT void JNICALL
Java_com_margelo_nitro_media_LameEncoder_nativeClose(JNIEnv*, jobject, jlong handle) {
  lame_t lame = toLame(handle);
  if (lame != nullptr) {
    lame_close(lame);
  }
}

} // extern "C"
