#!/bin/bash
# PyAV on an LGPL-only FFmpeg for macOS (one wheel per chip: arm64 / x86_64).
# The PyPI PyAV wheels bundle the GPL encoders x264 / x265. This builds FFmpeg from source with: FFmpeg's own
# decoders + dav1d (AV1, BSD-2-Clause), Apple's VideoToolbox (H.264 / HEVC encode + decode) and AudioToolbox, zlib.
# No --enable-gpl / --enable-nonfree, no capture devices, no network code, and the system libraries a build machine
# could pull in by itself switched off by name (SDL2, xz, bzip2, X11, iconv). Then PyAV
# from source against it, its dylibs put inside the wheel (delocate), and checks: LGPL, no x264 / x265, VideoToolbox
# encodes, the result decodes.
#   bash build_pyav_lgpl_mac.sh <out folder>
set -euo pipefail
OUT="${1:-build/pyav-lgpl}"
FFMPEG_TAG="n9.1"
DAV1D_TAG="1.5.3"
PYAV_VER="19.0.2"
ARCH="$(uname -m)"
if [ "$ARCH" = "arm64" ]; then TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"; else TARGET="${MACOSX_DEPLOYMENT_TARGET:-10.15}"; fi
export MACOSX_DEPLOYMENT_TARGET="$TARGET"
ROOT="$(pwd)"
WORK="$ROOT/build/pyav-work"
PREFIX="$WORK/prefix"
rm -rf "$WORK" && mkdir -p "$WORK" "$OUT"
OUT="$(cd "$OUT" && pwd)"

# meson + ninja from pip (ready-made for both chips); Homebrew only for the two small tools. On the Intel runner
# Homebrew has no ready-made packages any more: its meson built Python, cmake and OpenSSL from source for an hour.
python -m pip install --quiet meson ninja "cython>=3.1" setuptools wheel delocate
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
for t in nasm pkg-config; do
  command -v "$t" >/dev/null || brew install "$([ "$t" = pkg-config ] && echo pkgconf || echo "$t")" >/dev/null || true
done
for t in nasm meson ninja pkg-config; do command -v "$t" >/dev/null || { echo "STOP: $t missing"; exit 1; }; done

echo "== dav1d $DAV1D_TAG (static, inside libavcodec)"
git clone --quiet --depth 1 --branch "$DAV1D_TAG" https://code.videolan.org/videolan/dav1d.git "$WORK/dav1d"
meson setup "$WORK/dav1d/build" "$WORK/dav1d" --prefix="$PREFIX" --libdir=lib --default-library=static \
  --buildtype=release -Denable_tools=false -Denable_tests=false \
  -Dc_args="-mmacosx-version-min=$TARGET" -Dc_link_args="-mmacosx-version-min=$TARGET"
ninja -C "$WORK/dav1d/build" install

echo "== FFmpeg $FFMPEG_TAG (LGPL v3, shared)"
git clone --quiet --depth 1 --branch "$FFMPEG_TAG" https://github.com/FFmpeg/FFmpeg.git "$WORK/ffmpeg"
cd "$WORK/ffmpeg"
CONF=(--prefix="$PREFIX" --enable-shared --disable-static --enable-pic --enable-version3
      --disable-programs --disable-doc --disable-debug --disable-network --disable-indevs --disable-outdevs
      --disable-sdl2 --disable-lzma --disable-bzlib --disable-xlib --disable-libxcb --disable-iconv
      --disable-securetransport --disable-appkit --disable-avfoundation --disable-coreimage --disable-metal
      --enable-pthreads --enable-zlib --enable-videotoolbox --enable-audiotoolbox --enable-libdav1d
      --pkg-config-flags=--static
      --extra-cflags="-mmacosx-version-min=$TARGET" --extra-ldflags="-mmacosx-version-min=$TARGET")
PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" ./configure "${CONF[@]}"
make -j"$(sysctl -n hw.ncpu)" >/dev/null
make install >/dev/null
cd "$ROOT"
# PyAV finds FFmpeg through pkg-config, already when pip reads its source package
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
CFG="$(grep -h 'FFMPEG_CONFIGURATION' "$WORK/ffmpeg/config.h" | head -1)"
case "$CFG" in *enable-gpl*|*enable-nonfree*|*libx264*|*libx265*) echo "STOP: GPL in the configuration: $CFG"; exit 1;; esac

echo "== PyAV $PYAV_VER against it"
python -m pip download --quiet --no-binary :all: --no-deps "av==$PYAV_VER" -d "$WORK/src"
tar -xzf "$WORK/src/av-$PYAV_VER.tar.gz" -C "$WORK/src"
cd "$WORK/src/av-$PYAV_VER"
# one chip only (the runner's Python may be universal2) and the wheel tagged for the oldest macOS
ARCHFLAGS="-arch $ARCH" _PYTHON_HOST_PLATFORM="macosx-$TARGET-$ARCH" \
  python setup.py --ffmpeg-dir="$PREFIX" build_ext -j "$(sysctl -n hw.ncpu)" bdist_wheel -d "$WORK/raw"
cd "$ROOT"
DYLD_LIBRARY_PATH="$PREFIX/lib" delocate-wheel --require-archs "$ARCH" -w "$OUT" -v "$WORK"/raw/av-*.whl
WHL="$(ls "$OUT"/av-*.whl | head -1)"

echo "== checks"
python -m venv "$WORK/check"
"$WORK/check/bin/python" -m pip install --quiet "$WHL" numpy
"$WORK/check/bin/python" - <<'EOF'
import sys
from fractions import Fraction
import av, numpy as np
meta = av._core.library_meta["libavcodec"]
cfg = meta["configuration"]
bad = [f for f in ("--enable-gpl", "--enable-nonfree", "libx264", "libx265") if f in cfg]
assert not bad, bad
print("licence:", meta.get("license"))
assert "LGPL" in str(meta.get("license", "LGPL")), meta.get("license")
for c in ("libx264", "libx265"):
    assert c not in av.codecs_available, c
for c in ("h264_videotoolbox", "mpeg4", "h264", "hevc", "libdav1d", "vp9", "prores", "aac", "mp3", "flac", "opus"):
    print("  %-18s %s" % (c, "yes" if c in av.codecs_available else "MISSING"))
    assert c in av.codecs_available, c
import tempfile, os
# a virtual build Mac may have no hardware encoder: VideoToolbox (with Apple's software encoder allowed) is tried,
# MPEG-4 is the check's fallback; the libraries' own checks above are strict either way
enc = "h264_videotoolbox"
try:
    e = av.CodecContext.create(enc, "w")
    e.width, e.height, e.pix_fmt = 1280, 720, "yuv420p"
    e.time_base, e.framerate, e.bit_rate = Fraction(1, 30), Fraction(30, 1), 10000000
    e.options = {"allow_sw": "1"}
    pk = []
    for i in range(10):
        f = av.VideoFrame.from_ndarray(np.full((720, 1280, 3), i * 20, np.uint8), format="rgb24").reformat(format="yuv420p")
        f.pts = i
        pk += e.encode(f)
    pk += e.encode(None)
    print("h264_videotoolbox: %d packets" % len(pk))
    assert pk
except Exception as ex:
    print("WARNING: h264_videotoolbox does not encode on this machine (%r); checking with mpeg4" % (ex,))
    enc = "mpeg4"
path = os.path.join(tempfile.mkdtemp(), "check.mp4")
c = av.open(path, "w")
st = c.add_stream(enc, rate=30)
st.width, st.height, st.pix_fmt = 640, 360, "yuv420p"
if enc == "h264_videotoolbox":
    st.options = {"allow_sw": "1"}
for i in range(30):
    f = av.VideoFrame.from_ndarray(np.full((360, 640, 3), i * 8, np.uint8), format="rgb24")
    for p in st.encode(f):
        c.mux(p)
for p in st.encode(None):
    c.mux(p)
c.close()
with av.open(path) as c:
    n = sum(1 for _ in c.decode(video=0))
print("a %s file written and read back: %d frames" % (enc, n))
assert n == 30, n
print("ok")
EOF

{
  echo "PyAV $PYAV_VER on FFmpeg $FFMPEG_TAG (LGPL v3), $(uname -m), macOS $TARGET+, built $(date -u +%Y-%m-%d)"
  echo "wheel: $(basename "$WHL")  sha256 $(shasum -a 256 "$WHL" | cut -d' ' -f1)"
  echo "FFmpeg source: https://github.com/FFmpeg/FFmpeg/tree/$FFMPEG_TAG  (git $(git -C "$WORK/ffmpeg" rev-parse HEAD))"
  echo "dav1d source:  https://code.videolan.org/videolan/dav1d/-/tree/$DAV1D_TAG  (BSD-2-Clause, static in libavcodec)"
  echo "PyAV source:   https://pypi.org/project/av/$PYAV_VER/ (BSD-3-Clause)"
  echo "build script:  build_pyav_lgpl_mac.sh (https://github.com/antekmarek/pyav-lgpl-builds)"
  echo "$CFG"
} > "$OUT/BUILD_INFO-mac-$ARCH.txt"
cp "$WORK/ffmpeg/COPYING.LGPLv3" "$OUT/FFmpeg_LICENSE_LGPLv3.txt"
cp "$WORK/dav1d/COPYING" "$OUT/dav1d_LICENSE_BSD2.txt"
# the exact sources of what is inside (LGPL: the source of the library goes with the binary)
git -C "$WORK/ffmpeg" archive --format=tar.gz --prefix="ffmpeg-$FFMPEG_TAG/" -o "$OUT/ffmpeg-$FFMPEG_TAG-source.tar.gz" HEAD
git -C "$WORK/dav1d" archive --format=tar.gz --prefix="dav1d-$DAV1D_TAG/" -o "$OUT/dav1d-$DAV1D_TAG-source.tar.gz" HEAD
cp "$WORK/src/av-$PYAV_VER.tar.gz" "$OUT/av-$PYAV_VER-source.tar.gz"
ls -la "$OUT"
