#!/bin/bash
# innoextract for the release builds' GOG-installer route: Setup's "Browse for
# the GOG installer..." hands setup_populous_the_beginning_*.exe to the
# converter, which unpacks it with converter/innoextract/innoextract[.exe]
# (tools/convert_all.py unpack_installer). Every download is pinned by SHA-256.
#
#   tools/release/get_innoextract.sh OUT --windows   official 1.9 static build (win32)
#   tools/release/get_innoextract.sh OUT --linux     official 1.9 static build (amd64)
#   tools/release/get_innoextract.sh OUT --mac       built here from source for
#                                                    macOS 11 (arm64), static Boost
#                                                    1.83 + liblzma 5.4.6; needs cmake
#
# OUT receives innoextract[.exe] and license/ (innoextract: zlib licence;
# Boost: BSL-1.0; liblzma: public domain; on Linux also zlib/bzip2). innoextract
# 1.9 is from 2020 and uses Boost.Filesystem calls removed in 1.85, hence 1.83.
# --src-cache DIR reuses already-downloaded archives (they are still checked).
set -euo pipefail

OUT="${1:?usage: $0 OUT --windows|--linux|--mac [--src-cache DIR]}"
MODE="${2:?usage: $0 OUT --windows|--linux|--mac [--src-cache DIR]}"
CACHE=""
[ "${3:-}" = "--src-cache" ] && CACHE="${4:?}"

GH=https://github.com/dscharrer/innoextract/releases/download/1.9
WIN_ZIP=innoextract-1.9-windows.zip;  WIN_SHA=6989342c9b026a00a72a38f23b62a8e6a22cc5de69805cf47d68ac2fec993065
LIN_TXZ=innoextract-1.9-linux.tar.xz; LIN_SHA=008efe5011476ccc4aae17c3e22038b5a1bc5c7aad2b9d4d869537bf3874d21f
SRC_TGZ=innoextract-1.9.tar.gz;       SRC_SHA=6344a69fc1ed847d4ed3e272e0da5998948c6b828cb7af39c6321aba6cf88126
BOOST=boost_1_83_0.tar.bz2;           BOOST_SHA=6478edfe2f3305127cffe8caf73ea0176c53769f4bf1585be237eb30798c3b8e
BOOST_URL=https://archives.boost.io/release/1.83.0/source/$BOOST
XZ=xz-5.4.6.tar.gz;                   XZ_SHA=aeba3e03bf8140ddedf62a0a367158340520f6b384f75ca6045ccc6c0d43fd5c
XZ_URL=https://github.com/tukaani-project/xz/releases/download/v5.4.6/$XZ

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT/license"
OUT="$(cd "$OUT" && pwd)"

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -c1-64; else shasum -a 256 "$1" | cut -c1-64; fi; }

# fetch NAME URL SHA -> $WORK/NAME, verified
fetch() {
	if [ -n "$CACHE" ] && [ -f "$CACHE/$1" ]; then cp "$CACHE/$1" "$WORK/$1"
	else curl -fsSL --retry 3 -o "$WORK/$1" "$2"; fi
	local got; got="$(sha "$WORK/$1")"
	[ "$got" = "$3" ] || { echo "CHECKSUM MISMATCH $1: $got, expected $3"; exit 1; }
}

case "$MODE" in
--windows)
	fetch $WIN_ZIP $GH/$WIN_ZIP $WIN_SHA
	# Python's zipfile, not unzip: Git Bash on the Windows runners has none.
	PY="$(command -v python3 || command -v python)"
	(cd "$WORK" && "$PY" -m zipfile -e $WIN_ZIP win)
	cp "$WORK/win/innoextract.exe" "$OUT/"
	cp "$WORK"/win/license/* "$OUT/license/"
	cp "$WORK/win/README.txt" "$OUT/license/innoextract.README.txt"   # carries the zlib licence text
	;;
--linux)
	fetch $LIN_TXZ $GH/$LIN_TXZ $LIN_SHA
	(cd "$WORK" && tar xJf $LIN_TXZ)
	cp "$WORK/innoextract-1.9-linux/bin/amd64/innoextract" "$OUT/"
	chmod +x "$OUT/innoextract"
	cp "$WORK"/innoextract-1.9-linux/license/* "$OUT/license/"
	;;
--mac)
	command -v cmake >/dev/null || { echo "--mac needs cmake"; exit 2; }
	export MACOSX_DEPLOYMENT_TARGET=11.0
	ARCH="${ARCH:-arm64}"
	CFL="-arch $ARCH -mmacosx-version-min=11.0"
	J="$(sysctl -n hw.ncpu)"
	PFX="$WORK/prefix"
	fetch $XZ $XZ_URL $XZ_SHA
	fetch $BOOST $BOOST_URL $BOOST_SHA
	fetch $SRC_TGZ $GH/$SRC_TGZ $SRC_SHA
	cd "$WORK"
	tar xzf $XZ
	(cd xz-5.4.6 && CFLAGS="$CFL -O2" ./configure --prefix="$PFX" --disable-shared --enable-static \
		--disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo --disable-scripts \
		--disable-doc --disable-nls >/dev/null && make -j"$J" >/dev/null && make install >/dev/null)
	tar xjf $BOOST
	(cd boost_1_83_0 && ./bootstrap.sh >/dev/null && ./b2 -j"$J" -d0 --prefix="$PFX" \
		--with-iostreams --with-filesystem --with-date_time --with-system \
		--with-program_options --with-atomic \
		link=static variant=release threading=multi architecture=arm address-model=64 \
		cflags="$CFL" cxxflags="$CFL" linkflags="$CFL" \
		-sNO_LZMA=1 -sNO_ZSTD=1 install >/dev/null)
	tar xzf $SRC_TGZ
	mkdir innoextract-1.9/build
	# CMake 4 refuses innoextract's cmake_minimum_required(2.8); the env form
	# also reaches its cmake -P helper scripts (the version header).
	export CMAKE_POLICY_VERSION_MINIMUM=3.5
	(cd innoextract-1.9/build && cmake .. -DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
		-DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 -DCMAKE_PREFIX_PATH="$PFX" \
		-DBOOST_ROOT="$PFX" -DBoost_NO_SYSTEM_PATHS=ON -DUSE_STATIC_LIBS=ON \
		-DLZMA_INCLUDE_DIR="$PFX/include" -DLZMA_LIBRARY="$PFX/lib/liblzma.a" \
		-DUSE_ARC4=ON >/dev/null && make -j"$J" innoextract >/dev/null)
	cp innoextract-1.9/build/innoextract "$OUT/"
	cp innoextract-1.9/LICENSE "$OUT/license/innoextract.LICENSE"
	cp boost_1_83_0/LICENSE_1_0.txt "$OUT/license/Boost.LICENSE_1_0.txt"
	cp xz-5.4.6/COPYING "$OUT/license/liblzma.COPYING"
	# Nothing but the system's own libraries may be linked dynamically.
	if otool -L "$OUT/innoextract" | tail -n +2 | grep -v -E '^\s+/usr/lib/|^\s+/System/'; then
		echo "innoextract links a non-system library (above)"; exit 1
	fi
	vtool -show-build "$OUT/innoextract" | grep -E 'minos'
	;;
*) echo "unknown mode $MODE"; exit 2 ;;
esac
echo "innoextract -> $OUT"
ls -la "$OUT" "$OUT/license"
