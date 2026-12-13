# wimlib (vendored)

- Version: 1.14.5 (released 2026-01-30)
- Source: https://wimlib.net/downloads/wimlib-1.14.5.tar.gz
- SHA-256: 84221a3abd5b91228f15f8e6065c335a336237b5738197b75bf419eea561a194
- License: GPLv3+, with libwim additionally available under LGPLv2.1+ (see COPYING)

Vendored into `Sources/CWimlib`:
- `src/*.c` (library sources, excluding Windows-only `win32_*.c`, `wimboot.c`, NTFS-3G and test-support files)
- `include/wimlib.h` (public API)
- `internal/wimlib/*.h`, `internal/wimlib_tchar.h` (unmodified internal headers)
- `internal/config.h` (hand-written equivalent of `./configure --without-ntfs-3g --without-fuse` on macOS)

To update: replace those files from a new release tarball, review `config.h.in` for new
`HAVE_*` checks, and run `swift test`.
