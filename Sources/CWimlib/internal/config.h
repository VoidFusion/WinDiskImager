/*
 * config.h for wimlib 1.14.5, hand-written for macOS (Darwin, arm64 + x86_64).
 *
 * Equivalent to the output of:
 *     ./configure --without-ntfs-3g --without-fuse
 * on macOS. Only values that differ from the autoconf defaults are defined.
 * This build of libwim does NOT link libntfs-3g, so the LGPLv2.1+ / GPLv3+
 * dual-license option described in ThirdParty/wimlib/COPYING applies.
 */
#ifndef WINDISKIMAGER_WIMLIB_CONFIG_H
#define WINDISKIMAGER_WIMLIB_CONFIG_H

#define PACKAGE "wimlib"
#define PACKAGE_NAME "wimlib"
#define PACKAGE_TARNAME "wimlib"
#define PACKAGE_VERSION "1.14.5"
#define PACKAGE_STRING "wimlib 1.14.5"
#define PACKAGE_BUGREPORT "https://wimlib.net/forums/"
#define PACKAGE_URL "https://wimlib.net"
#define VERSION "1.14.5"

#define STDC_HEADERS 1

/* Headers available on macOS */
#define HAVE_ALLOCA_H 1
#define HAVE_DLFCN_H 1
#define HAVE_ERRNO_H 1
#define HAVE_GLOB_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_MACHINE_ENDIAN_H 1
#define HAVE_STDARG_H 1
#define HAVE_STDDEF_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRINGS_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_FILE_H 1
#define HAVE_SYS_STAT_H 1
#define HAVE_SYS_SYSCALL_H 1
#define HAVE_SYS_SYSCTL_H 1
#define HAVE_SYS_TIMES_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_TIME_H 1
#define HAVE_UNISTD_H 1
#define HAVE_UTIME_H 1

/* Not available on macOS: byteswap.h, endian.h, sys/byteorder.h,
 * sys/endian.h. sys/xattr.h exists but has a Darwin-specific API that wimlib
 * does not use (it needs the Linux l*xattr() family), so leave it undefined. */

/* Functions available on macOS */
#define HAVE_FDOPENDIR 1
#define HAVE_FLOCK 1
#define HAVE_FSTATAT 1
#define HAVE_FUTIMENS 1
#define HAVE_OPENAT 1
#define HAVE_READLINKAT 1
#define HAVE_UTIMENSAT 1
#define HAVE_GETOPT_LONG_ONLY 1

/* Not available: mempcpy, posix_fallocate, llistxattr, lgetxattr,
 * lsetxattr. struct stat uses st_mtimespec, not st_mtim, so
 * HAVE_STAT_NANOSECOND_PRECISION stays undefined. */

#define HAVE_PTHREAD 1
#define HAVE_PTHREAD_PRIO_INHERIT 1

/* No NTFS-3G, no FUSE (wimmount is not needed). */
/* #undef WITH_NTFS_3G */
/* #undef WITH_FUSE */
/* #undef ENABLE_TEST_SUPPORT */

#endif /* WINDISKIMAGER_WIMLIB_CONFIG_H */
