# PyAV on an LGPL-only FFmpeg (macOS)

The PyAV wheels on PyPI bundle FFmpeg with the GPL encoders x264 and x265, so the whole bundle is under the GPL.
This repository builds [PyAV](https://github.com/PyAV-Org/PyAV) 19.0.2 against an FFmpeg n9.1 that is LGPL v3 only,
for macOS on Apple silicon (arm64, macOS 11+) and Intel (x86_64, macOS 10.15+).

## What is in it

| Part | Version | Licence |
|---|---|---|
| FFmpeg (libavcodec, libavformat, libavutil, libswscale, libswresample, libavfilter, libavdevice) | n9.1 | LGPL v3 (`--enable-version3`, no `--enable-gpl`, no `--enable-nonfree`) |
| dav1d (AV1 decoder, static inside libavcodec) | 1.5.3 | BSD-2-Clause |
| PyAV | 19.0.2 | BSD-3-Clause |

H.264 / HEVC encoding uses Apple's VideoToolbox (part of macOS). Decoding uses FFmpeg's own decoders and dav1d.
x264 and x265 are not included. Capture devices and network protocols are switched off.

## Build

Everything is in `build_pyav_lgpl_mac.sh`. GitHub Actions runs it on both chips (Actions > Build > Run workflow),
checks the result (no GPL configuration, no x264 / x265, VideoToolbox encodes, the file decodes), and attaches it to
the release `pyav-lgpl-19.0.2-n9.1`. On a Mac with Homebrew and Python 3.12:

```
bash build_pyav_lgpl_mac.sh out
```

## Sources

Each release carries the exact source of FFmpeg, dav1d and PyAV that its wheels were built from
(`*-source.tar.gz`), the build configuration (`BUILD_INFO-mac-*.txt`) and the licences. To use a modified FFmpeg,
change the script's `FFMPEG_TAG` (or point it at your own tree) and rebuild; the wheel's dylibs can also be swapped
for your own build of the same version.
