#!/usr/bin/env bash
# Build the MINIMAL, LGPL ffmpeg + ffprobe the player-side converter needs
# (docs/release/README.md 3.3), from pinned sources.
#
#   tools/release/build_ffmpeg.sh <out-dir>                 native (macOS, Linux)
#   tools/release/build_ffmpeg.sh <out-dir> --windows       cross, on Linux with mingw-w64
#
# <out-dir> gets ffmpeg[.exe], ffprobe[.exe], COPYING.LGPLv2.1, LAME-COPYING and
# SOURCES.txt (exact URLs, SHA-256 and configure lines: the LGPL "where is the
# source" answer). tools/release/build.sh copies the folder to
# converter/ffmpeg/, where tools/convert_all.py looks first.
#
# What is enabled is exactly what the converter's ffmpeg calls use
# (tools/convert_media.py, tools/convert_fmv.py):
#   input   the EA 'SCHl' container (Fmv/*.TGQ) with EA TQI video and EA
#           ADPCM audio; raw MPEG audio (the drones' MP2)
#   output  PNG and JPEG frames (image2), WAV (pcm_s16le), MP3 (libmp3lame)
#   filters scale plus what ffmpeg inserts for format/rate conversion
#   ffprobe for stream info (JSON)
# Not --enable-gpl, not --enable-nonfree; autodetection off, so nothing else
# (VideoToolbox, OpenSSL, ...) can slip in. The versions match the ffmpeg that
# made the committed gamedata/ (FFmpeg 8.1.2, LAME 4.0), so the output can be
# held byte for byte.
#
# Needs: a C toolchain, make, nasm (x86 only), curl; --windows needs
# x86_64-w64-mingw32-gcc.
set -euo pipefail

FFMPEG_VERSION=8.1.2
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz"
FFMPEG_SHA256=464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c
LAME_VERSION=4.0
LAME_URL="https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz"
LAME_SHA256=3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb
ZLIB_VERSION=1.3.1                    # Windows only: macOS and Linux link the system zlib
ZLIB_URL="https://zlib.net/fossils/zlib-$ZLIB_VERSION.tar.gz"
ZLIB_SHA256=9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23

OUT="$(mkdir -p "$1" && cd "$1" && pwd)"; shift
WINDOWS=""; [ "${1:-}" = "--windows" ] && WINDOWS=1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ffbuild.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
PREFIX="$WORK/prefix"
JOBS="$( (nproc || sysctl -n hw.ncpu) 2>/dev/null || echo 4)"
SOURCES="$OUT/SOURCES.txt"
: > "$SOURCES"

fetch() {  # url sha256 -> extracted dir name on stdout
	local url="$1" want="$2" f="$WORK/$(basename "$1")"
	curl -fsSL --retry 3 -o "$f" "$url"
	local got; got="$( (sha256sum "$f" 2>/dev/null || shasum -a 256 "$f") | cut -d' ' -f1)"
	echo "SOURCE $url sha256=$got" | tee -a "$SOURCES" >&2
	if [ -n "$want" ] && [ "$got" != "$want" ]; then
		echo "BUILD FAILED: $url has sha256 $got, pinned $want" >&2; exit 1
	fi
	tar -xf "$f" -C "$WORK"
}

HOSTFLAGS=(); CROSS=()
if [ -n "$WINDOWS" ]; then
	HOSTFLAGS=(--host=x86_64-w64-mingw32)
	CROSS=(--arch=x86_64 --target-os=mingw32 --cross-prefix=x86_64-w64-mingw32-
	       --extra-ldflags="-static -static-libgcc -L$PREFIX/lib")
	fetch "$ZLIB_URL" "$ZLIB_SHA256"
	(cd "$WORK/zlib-$ZLIB_VERSION" && make -f win32/Makefile.gcc PREFIX=x86_64-w64-mingw32- \
		BINARY_PATH="$PREFIX/bin" INCLUDE_PATH="$PREFIX/include" LIBRARY_PATH="$PREFIX/lib" \
		-j"$JOBS" install >/dev/null)
	echo "BUILT zlib $ZLIB_VERSION: make -f win32/Makefile.gcc PREFIX=x86_64-w64-mingw32-" >> "$SOURCES"
else
	export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"
	CROSS=(--extra-ldflags="-L$PREFIX/lib")
fi

fetch "$LAME_URL" "$LAME_SHA256"
LAME_CONF=(--prefix="$PREFIX" --enable-static --disable-shared --disable-frontend
           --disable-decoder ${HOSTFLAGS[@]+"${HOSTFLAGS[@]}"})   # bash 3.2: empty array
(cd "$WORK/lame-$LAME_VERSION" && ./configure "${LAME_CONF[@]}" >/dev/null && make -j"$JOBS" >/dev/null && make install >/dev/null)
echo "BUILT LAME $LAME_VERSION: ./configure ${LAME_CONF[*]}" >> "$SOURCES"

fetch "$FFMPEG_URL" "$FFMPEG_SHA256"
FF_CONF=(
	--prefix="$PREFIX" --enable-static --disable-shared
	--disable-autodetect --disable-everything --disable-doc --disable-debug
	--disable-network --disable-ffplay --enable-ffmpeg --enable-ffprobe
	--enable-zlib --enable-libmp3lame --enable-swscale --enable-swresample
	--enable-protocol=file,pipe
	--enable-demuxer=ea,mp3,wav
	--enable-decoder=eatqi,adpcm_ea,mp2,mp2float,mp3,mp3float,pcm_s16le
	--enable-parser=mpegaudio
	--enable-encoder=png,mjpeg,pcm_s16le,libmp3lame
	--enable-muxer=image2,wav,mp3
	--enable-filter=scale,format,null,anull,aformat,aresample
	--extra-cflags="-I$PREFIX/include"
	${CROSS[@]+"${CROSS[@]}"}
)
(cd "$WORK/ffmpeg-$FFMPEG_VERSION" && ./configure "${FF_CONF[@]}" > "$WORK/ff-configure.log" 2>&1 \
	|| { tail -30 "$WORK/ff-configure.log"; exit 1; }
 make -j"$JOBS" >/dev/null && make install >/dev/null)
echo "BUILT FFmpeg $FFMPEG_VERSION: ./configure ${FF_CONF[*]}" >> "$SOURCES"

EXT=""; [ -n "$WINDOWS" ] && EXT=".exe"
for b in ffmpeg ffprobe; do
	[ -s "$PREFIX/bin/$b$EXT" ] || { echo "BUILD FAILED: no $b$EXT was built"; exit 1; }
done
cp "$PREFIX/bin/ffmpeg$EXT" "$PREFIX/bin/ffprobe$EXT" "$OUT/"
cp "$WORK/ffmpeg-$FFMPEG_VERSION/COPYING.LGPLv2.1" "$OUT/"
cp "$WORK/lame-$LAME_VERSION/COPYING" "$OUT/LAME-COPYING"
grep -q "^License: LGPL" "$WORK/ff-configure.log" || { grep "^License" "$WORK/ff-configure.log"; echo "BUILD FAILED: not an LGPL configuration"; exit 1; }
"$OUT/ffmpeg$EXT" -hide_banner -L 2>/dev/null | head -3 || true    # cross builds cannot run here
echo "built $OUT ($(du -sh "$OUT" | cut -f1)):"; ls -l "$OUT"
