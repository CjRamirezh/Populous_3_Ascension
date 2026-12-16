#!/usr/bin/env bash
# Build the Linux tester build's native pieces inside an Ubuntu 22.04
# container, so they need nothing newer than glibc 2.35 (Ubuntu 22.04,
# Mint 21, Debian 12 and later) whatever distro the build machine runs:
#
#   tools/release/build_linux_deps.sh <out-dir>
#
# <out-dir> gets:
#   native/     libpopulous_native.linux.template_release.x86_64.so
#   ffmpeg/     the pinned minimal LGPL ffmpeg + ffprobe (build_ffmpeg.sh)
#   converter/  tools/convert_all.py frozen with PyInstaller (freeze_converter.sh)
# tools/release/build.sh linux --deps <out-dir> packs them into the bundle.
#
# Built on the host, these would take the host's glibc: an Arch-built native
# library needs glibc 2.43 and fails to load on Mint 22 (2.39), and the frozen
# converter carries a libstdc++ that needs 2.38. The ffmpeg must be the pinned
# one, not the player's: Ubuntu 24.04's ffprobe 6.1 reports the FMVs' EA TQI
# streams as 15 fps instead of 25, and the cutscenes play too slowly.
#
# Needs podman or docker (CONTAINER=docker to choose; rootless podman needs
# the caller in /etc/subuid and /etc/subgid) and network access in
# the container (apt, PyPI, the godot-cpp and ffmpeg sources). The repository
# is mounted read-only; nothing is written into it. Takes ~10-20 minutes.
set -euo pipefail

IMAGE="${LINUX_DEPS_IMAGE:-docker.io/library/ubuntu:22.04}"
PYTHON_VERSION=3.13

if [ "${1:-}" = "--inside" ]; then
	# ---- runs in the container: /src = the repository (read-only), /out ----
	export DEBIAN_FRONTEND=noninteractive PYTHONDONTWRITEBYTECODE=1
	trap 'chown -R "$HOST_UID:$HOST_GID" /out' EXIT   # even after a failure
	apt-get -o Acquire::Retries=3 update -qq
	apt-get -o Acquire::Retries=3 install -y -qq --no-install-recommends \
		build-essential nasm pkg-config curl ca-certificates git xz-utils zlib1g-dev \
		python3-pip binutils > /dev/null
	python3 -m pip install -q uv
	uv python install -q "$PYTHON_VERSION"
	uv venv -q --python "$PYTHON_VERSION" /venv
	uv pip install -q --python /venv/bin/python scons pyinstaller pefile capstone pillow
	export PATH="/venv/bin:$PATH"
	JOBS="$(nproc)"

	echo "== native route library"
	mkdir -p /work/native
	cp -R /src/native/src /src/native/SConstruct /src/native/fetch_godot_cpp.sh /work/native/
	/work/native/fetch_godot_cpp.sh
	scons -C /work/native platform=linux target=template_release -j"$JOBS" > /work/scons.log 2>&1 \
		|| { tail -30 /work/scons.log; echo "BUILD FAILED: native"; exit 1; }
	mkdir -p /out/native
	cp /work/native/bin/libpopulous_native.linux.template_release.x86_64.so /out/native/

	echo "== ffmpeg"
	/src/tools/release/build_ffmpeg.sh /out/ffmpeg

	echo "== converter"
	PYTHON=/venv/bin/python /src/tools/release/freeze_converter.sh /work/freeze/dist > /work/freeze.log 2>&1 \
		|| { tail -30 /work/freeze.log; echo "BUILD FAILED: freeze"; exit 1; }
	cp -R /work/freeze/dist/convert_all /out/converter

	echo "== newest glibc each binary needs (must be <= 2.35)"
	worst=0
	while IFS= read -r f; do
		v="$(objdump -T "$f" 2>/dev/null | grep -oE 'GLIBC_2\.[0-9]+' | sort -Vu | tail -1)"
		[ -n "$v" ] || continue
		if [ "${v#GLIBC_2.}" -gt 35 ]; then echo "  $v $f"; worst=1; fi
	done < <(find /out -type f \( -name '*.so*' -o -perm -u+x \))
	[ "$worst" = 0 ] || { echo "BUILD FAILED: a binary needs glibc newer than 2.35 (above)"; exit 1; }
	echo "  all <= GLIBC_2.35"
	exit 0
fi

# ---- runs on the host -------------------------------------------------------
[ $# -eq 1 ] || { sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }
PROJ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
[ -z "$(ls -A "$OUT")" ] || { echo "BUILD FAILED: $OUT is not empty"; exit 2; }
CONTAINER="${CONTAINER:-$(command -v podman || command -v docker || true)}"
[ -n "$CONTAINER" ] || { echo "BUILD FAILED: needs podman or docker"; exit 2; }

# The files the container writes must end up the caller's. Rootless podman
# maps the container's root to the caller already (a chown would map away);
# rootful docker writes as real root, so chown to the caller.
OWNER_UID="$(id -u)"; OWNER_GID="$(id -g)"
if [ "$(basename "$CONTAINER")" = podman ] \
		&& [ "$("$CONTAINER" info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" = true ]; then
	OWNER_UID=0; OWNER_GID=0
fi

echo "building in $IMAGE with $CONTAINER -> $OUT"
"$CONTAINER" run --rm --security-opt label=disable \
	-e HOST_UID="$OWNER_UID" -e HOST_GID="$OWNER_GID" \
	-v "$PROJ:/src:ro" -v "$OUT:/out" \
	"$IMAGE" bash /src/tools/release/build_linux_deps.sh --inside
echo "BUILT $OUT:"; ls -l "$OUT" "$OUT/native" "$OUT/ffmpeg"
