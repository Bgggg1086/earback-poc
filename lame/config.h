/* Minimal LAME configuration for iOS (encoder only, no mpglib decoder). */
#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_STDINT_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
#define TIME_WITH_SYS_TIME 1
#define LAME_LIBMP3LAME 1

/* LAME's fast-log helper uses this type name in a header prototype even
   when USE_FAST_LOG is off. */
typedef float ieee754_float32_t;

#endif
