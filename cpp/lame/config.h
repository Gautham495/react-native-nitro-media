/*
 * Minimal hand-written config.h for building libmp3lame 3.100 (encoder only)
 * inside react-native-nitro-media. Replaces the autoconf-generated file.
 * No decoder (mpglib), no frontend, no x86 assembly.
 */
#ifndef NITRO_MEDIA_LAME_CONFIG_H
#define NITRO_MEDIA_LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDINT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_STRING_H 1
#define HAVE_STRINGS_H 1
#define HAVE_STDLIB_H 1
#define HAVE_MEMCPY 1
#define HAVE_STRCHR 1
#define HAVE_STRTOL 1

#include <stdint.h>

/* LAME wants these IEEE typedefs when its configure script did not run. */
typedef float ieee754_float32_t;
typedef double ieee754_float64_t;
typedef long double ieee854_float80_t;

#define SIZEOF_SHORT 2
#define SIZEOF_INT 4
#define SIZEOF_FLOAT 4
#define SIZEOF_DOUBLE 8

#define PACKAGE "lame"
#define VERSION "3.100"

#endif
