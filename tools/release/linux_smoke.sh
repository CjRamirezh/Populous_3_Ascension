#!/usr/bin/env bash
# Start an UNPACKED Linux tester build on a virtual screen, as a new player:
# an empty home folder, the game in Wine's default place. Pictures and logs go
# to <out>; fails on a script error, a crash or a missing step.
#
#   tools/release/linux_smoke.sh <PopulousAscension dir> <game dir> <out dir>
#
# 1. first launch: Setup must find the game by itself
# 2. the bundled converter makes the data where the game keeps it
# 3. Faithful and Ascension each start with that data and stay up
#
# Needs xvfb, a software Vulkan driver (mesa-vulkan-drivers), imagemagick,
# python3-xlib (the close request a window manager would send).
set -euo pipefail
APP="$(cd "$1" && pwd)"; GAME="$(cd "$2" && pwd)"; OUT="$(cd "$3" && pwd)"
export HOME; HOME="$(mktemp -d)"
unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME
mkdir -p "$HOME/.wine/drive_c/GOG Games"
ln -s "$GAME" "$HOME/.wine/drive_c/GOG Games/Populous - The Beginning"
export DISPLAY=:97
Xvfb :97 -noreset -screen 0 1280x720x24 >/dev/null 2>&1 & XPID=$!
PID=""
trap 'kill $PID $XPID 2>/dev/null || true' EXIT
sleep 2
# Godot looks these names up without creating them (display_server_x11.cpp:6989).
# Every desktop's window manager has made them; a bare Xvfb has not, and the game
# would then ignore a close request. -noreset keeps them between launches.
/usr/bin/python3 -c 'from Xlib import display
d = display.Display()
for n in ("WM_PROTOCOLS", "WM_DELETE_WINDOW"): d.intern_atom(n)
d.sync()'

close_window() {  # what clicking the X does: WM_DELETE_WINDOW to the game's window
	/usr/bin/python3 - <<'PY'
from Xlib import X, display
from Xlib.protocol import event
d = display.Display()
proto, delete = d.intern_atom("WM_PROTOCOLS"), d.intern_atom("WM_DELETE_WINDOW")
def walk(w):
    yield w
    for c in w.query_tree().children:
        yield from walk(c)
hit = 0
for w in walk(d.screen().root):
    p = w.get_full_property(proto, X.AnyPropertyType)
    if p and delete in p.value and w.get_attributes().map_state == X.IsViewable:
        w.send_event(event.ClientMessage(window=w, client_type=proto, data=(32, [delete, X.CurrentTime, 0, 0, 0])))
        hit += 1
d.sync()
print("close sent to %d window(s)" % hit)
raise SystemExit(0 if hit else 1)
PY
}

run() {  # name seconds args...   pictures at half time and at the end
	local name="$1" secs="$2"; shift 2
	echo "== $name: $*"
	# stdbuf: a release build writes its log only when the buffer fills.
	stdbuf -oL -eL "$APP/PopulousAscension.x86_64" --audio-driver Dummy --resolution 1280x720 --position 0,0 -- "$@" \
		> "$OUT/$name.log" 2>&1 & PID=$!
	sleep $((secs / 2)); import -window root "$OUT/${name}_1.png" || true
	sleep $((secs - secs / 2)); import -window root "$OUT/${name}_2.png" || true
	if ! kill -0 "$PID" 2>/dev/null; then
		tail -40 "$OUT/$name.log"; echo "SMOKE FAILED: $name stopped by itself"; exit 1
	fi
	# Close the window as a player does, and hold the exit to a clean one.
	local rc=0
	close_window || { echo "SMOKE FAILED: no $name window to close"; exit 1; }
	for _ in $(seq 60); do kill -0 "$PID" 2>/dev/null || break; sleep 1; done
	if kill -0 "$PID" 2>/dev/null; then echo "SMOKE FAILED: $name did not close"; exit 1; fi
	wait "$PID" || rc=$?; PID=""
	echo "$name closed with exit code $rc"
	[ "$rc" = 0 ] || { tail -30 "$OUT/$name.log"; echo "SMOKE FAILED: $name crashed on exit"; exit 1; }
	grep -E "Vulkan|OpenGL|DATA_MOUNT|ASSET_MOUNT|ROUTE_LIB|SETUP" "$OUT/$name.log" || true
	if grep -E "SCRIPT ERROR|SHADER ERROR|Parse Error|Failed to load script" -A3 "$OUT/$name.log"; then
		echo "SMOKE FAILED: errors in $name"; exit 1
	fi
}

run setup 30
grep -q "DATA_MOUNT setup needed" "$OUT/setup.log" || { echo "SMOKE FAILED: Setup did not open"; exit 1; }
grep "ROUTE_LIB" "$OUT/setup.log"
grep -q "ROUTE_LIB native" "$OUT/setup.log" || { echo "SMOKE FAILED: the route planner's native library did not load"; exit 1; }
DATA="$HOME/.local/share/Populous Ascension"
[ -d "$DATA" ] || { find "$HOME" -maxdepth 5 | head -40; echo "SMOKE FAILED: no $DATA"; exit 1; }
"$APP/converter/convert_all" --player --src "$GAME" --out "$DATA" > "$OUT/convert.log"
grep '^DONE' "$OUT/convert.log"
run faithful 90 --edition faithful
run ascension 150 --edition ascension
for e in faithful ascension; do
	! grep -q "setup needed" "$OUT/$e.log" || { echo "SMOKE FAILED: $e did not accept the converted data"; exit 1; }
done
echo "SMOKE OK"
