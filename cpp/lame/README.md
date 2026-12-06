# Vendored LAME 3.100 (encoder only)

Source: LAME 3.100, https://lame.sourceforge.io (files copied unmodified from
the `libmp3lame/` and `include/` directories of the 3.100 release).

- Only the encoder sources are here: no `mpglib` decoder, no frontend, no
  x86 assembly.
- `config.h` is hand-written for this build and replaces the file that
  LAME's `configure` script would generate.
- Used on **Android only**, compiled by `android/CMakeLists.txt` into its own
  shared library (`libnitromedialame.so`). iOS uses the prebuilt
  `LAME-xcframework` pod instead.

License: LGPL (see `COPYING` and `LICENSE-LAME`). The rest of this repository
is MIT; this directory keeps LAME's license.
