/* What LAME's configure script would find on iOS (and on Linux, where its build is checked): a standard C library
   with stdint.h. Used for the LAME target in project.yml (HAVE_CONFIG_H). No SSE or assembly code, and no
   TAKEHIRO_IEEE754_HACK / USE_FAST_LOG: configure only turns those on for x86 and PowerPC, not ARM. */
#ifndef LAME_CONFIG_H
#define LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_UNISTD_H 1
/* machine.h would otherwise map these to the old BSD index() and bcopy() */
#define HAVE_STRCHR 1
#define HAVE_MEMCPY 1

/* the fixed-size types come from stdint.h; only LAME's own float names need a typedef */
#define HAVE_INT8_T 1
#define HAVE_INT16_T 1
#define HAVE_INT32_T 1
#define HAVE_INT64_T 1
#define HAVE_UINT8_T 1
#define HAVE_UINT16_T 1
#define HAVE_UINT32_T 1
#define HAVE_UINT64_T 1
typedef float ieee754_float32_t;
typedef double ieee754_float64_t;
typedef long double ieee854_float80_t;

#define LAME_LIBRARY_BUILD 1

/* Xcode's Debug configuration defines DEBUG, which makes LAME print every frame's details to stderr */
#undef DEBUG

#endif /* LAME_CONFIG_H */
