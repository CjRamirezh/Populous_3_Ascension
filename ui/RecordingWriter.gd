extends RefCounted
# OURS: one F10 recording's disk side - the frame PNGs and the mp4 join.
#
# Frames are written by this object's OWN threads and the join is a separate
# ffmpeg PROCESS, so nothing here touches Godot's WorkerThreadPool. That is
# deliberate (2026-10-29, "the game crashed on quit after an F10"): the frame
# writes used to be plain `WorkerThreadPool.add_task` lambdas, which are
# LOW-PRIORITY, and Godot 4.6.3 runs at most `threads * 0.3` of those at once -
# two on an 8-thread M1. A recording queued ~100 PNG saves of ~2 MB into that
# two-lane queue, so they drained at 2-3 a second and the join (another
# low-priority task) waited behind them. Quit inside that window and the engine
# hangs for good: WorkerThreadPool::exit_languages_threads wakes every worker
# ONCE, a worker that finds the low-priority queue non-empty goes back to sleep
# without counting itself idle, and when the queue drains nobody wakes it again
# (worker_thread_pool.cpp, _handle_runlevel RUNLEVEL_PRE_EXIT_LANGUAGES). The
# main thread sits in that wait at +88 forever with all eight workers idle -
# the exact sample of the hung game. Our own threads avoid the lane entirely,
# and Main joins them in _exit_tree, before the engine's own shutdown runs.
#
# Life cycle: start() -> push() per frame -> close() when the clip ends ->
# poll() each frame (spawns ffmpeg once every frame is on disk, then reports
# when ffmpeg is done) -> or shutdown() at quit, which writes what is queued,
# joins the threads and leaves ffmpeg running detached so the mp4 still lands.

const WRITERS := 4

var n := 0                      # recording number (log lines)
var dir := ""                   # absolute frame directory
var frames := 0                 # frames pushed
var fps := 15.0                 # achieved capture rate, set by Main at close
# A TEST SEAM: a shell command that replaces the ffmpeg join; "" = ffmpeg run
# directly (default_join_args). Tests swap in a harmless one. Its exit status lands in <dir>/.join_rc.
var join_cmd := ""
# Frames wider than this are scaled down (bilinear) ON THE WRITER THREAD before
# the PNG is encoded. A Retina window is ~2880 px wide: encoding 4.4 Mpx PNGs
# (~0.15 s each, four threads) at 15 Hz took more CPU than the game itself and
# cut the captured rate to 6.8 fps. 1920 keeps a clip's detail and is what the
# mp4 viewers play anyway. 0 = never scale.
var max_width := 1920

var _threads: Array = []
var _mutex := Mutex.new()
var _sem := Semaphore.new()
var _queue: Array = []          # [Image, path]
var _closed := false
var _written := 0
var _joined_threads := false
var _pid := -1                  # ffmpeg's shell; -1 = not spawned
var _reported := false
var _direct := false            # the join is ffmpeg itself (no shell wrote .join_rc)
var _ffmpeg_missing := false


func start(writers := WRITERS) -> void:
	for i in range(maxi(1, writers)):
		var t := Thread.new()
		# Low priority: the encode must yield to the game's render thread.
		t.start(_writer_loop, Thread.PRIORITY_LOW)
		_threads.append(t)


# Queue one frame. `img` is owned by the writer from here on.
func push(img: Image) -> void:
	var path := "%s/f_%04d.png" % [dir, frames]
	frames += 1
	_mutex.lock()
	_queue.append([img, path])
	_mutex.unlock()
	_sem.post()


# No more frames: each writer exits once the queue is empty.
func close() -> void:
	_mutex.lock()
	if _closed:
		_mutex.unlock()
		return
	_closed = true
	_mutex.unlock()
	for i in range(_threads.size()):
		_sem.post()


func written() -> int:
	_mutex.lock()
	var w := _written
	_mutex.unlock()
	return w


# Every pushed frame is on disk and the writers have exited.
func frames_done() -> bool:
	_mutex.lock()
	var done := _closed and _written >= frames
	_mutex.unlock()
	if not done:
		return false
	for t in _threads:
		if (t as Thread).is_alive():
			return false
	_join_threads()
	return true


# Called once a frame by Main. Returns "" while there is nothing to say,
# "joining" the frame the ffmpeg process is spawned, and "saved"/"failed"
# once, when it exits.
func poll() -> String:
	if _reported:
		return ""
	if _pid < 0:
		if not frames_done():
			return ""
		spawn_join()
		return "joining" if _pid >= 0 else _finish()
	if OS.is_process_running(_pid):
		return ""
	return _finish()


func spawn_join() -> void:
	if _pid >= 0:
		return
	DirAccess.remove_absolute(dir + "/.join_rc")
	DirAccess.remove_absolute(dir + ".mp4")
	if join_cmd != "":
		# Test seam only (never set in the game): a shell command, POSIX hosts.
		_pid = OS.create_process("/bin/sh", ["-c", "( %s ) </dev/null >'%s/join.log' 2>&1; echo $? > '%s/.join_rc'" % [join_cmd, dir, dir]])
		return
	# The real join: ffmpeg called DIRECTLY with an argument array, no /bin/sh
	# (Windows has none; docs/release/README.md 3.1 item 4). No ffmpeg found =
	# no mp4, and the PNG frames stay where they are.
	var exe := ffmpeg_path()
	if exe == "":
		_ffmpeg_missing = true
		return
	_direct = true
	_pid = OS.create_process(exe, default_join_args())


# The ffmpeg to run: beside the game's executable (a release bundles it there,
# or in converter/), then every PATH folder, then the Homebrew/usr-local folders
# a macOS GUI launch does not have on PATH. "" when there is none.
static func ffmpeg_path(extra_dirs: PackedStringArray = PackedStringArray()) -> String:
	var name := "ffmpeg.exe" if OS.has_feature("windows") else "ffmpeg"
	var base := OS.get_executable_path().get_base_dir()
	var dirs: Array = [base, base.path_join("converter"), base.path_join("ffmpeg")]
	for d in extra_dirs:
		dirs.append(d)
	var sep := ";" if OS.has_feature("windows") else ":"
	for d in OS.get_environment("PATH").split(sep, false):
		dirs.append(d)
	if not OS.has_feature("windows"):
		dirs.append("/opt/homebrew/bin")
		dirs.append("/usr/local/bin")
	for d in dirs:
		var p := String(d).path_join(name)
		if FileAccess.file_exists(p):
			return p
	return ""


# ffmpeg over the frames (and the game's sound, when it was captured), as an
# argument array. The frame rate is the one actually achieved, so picture and
# sound stay in step even when the game ran below RECORD_FPS. -nostdin: a game
# started from a terminal must not hand ffmpeg the player's keyboard.
func default_join_args() -> PackedStringArray:
	var a := PackedStringArray(["-v", "error", "-nostdin", "-y", "-framerate", "%.3f" % fps,
		"-i", dir + "/f_%04d.png"])
	if FileAccess.file_exists(dir + "/audio.wav"):
		a.append_array(["-i", dir + "/audio.wav", "-c:a", "aac", "-shortest"])
	a.append_array(["-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
		dir + ".mp4"])
	return a


func join_started() -> bool:
	return _pid >= 0


# The join's exit status, or -1 while unknown.
func join_rc() -> int:
	if _ffmpeg_missing:
		return 127
	if _direct:
		# No shell wrote an exit status: the clip itself is the verdict.
		var m := FileAccess.open(dir + ".mp4", FileAccess.READ)
		return 0 if m != null and m.get_length() > 0 else 1
	var f := FileAccess.open(dir + "/.join_rc", FileAccess.READ)
	if f == null:
		return -1
	var s := f.get_as_text().strip_edges()
	return int(s) if s.is_valid_int() else -1


func _finish() -> String:
	_reported = true
	return "saved" if join_rc() == 0 else "failed"


# Quit: write every queued frame (bounded - a clip is at most ~150 of them),
# join the threads, and start the join if it has not started. ffmpeg runs as
# its own process and outlives the game, so the mp4 still appears.
func shutdown() -> void:
	close()
	_join_threads()
	if _pid < 0 and frames > 0:
		spawn_join()


func _join_threads() -> void:
	if _joined_threads:
		return
	_joined_threads = true
	for t in _threads:
		(t as Thread).wait_to_finish()


func _writer_loop() -> void:
	while true:
		_sem.wait()
		_mutex.lock()
		if _queue.is_empty():
			var done := _closed
			_mutex.unlock()
			if done:
				return
			continue
		var job: Array = _queue.pop_front()
		_mutex.unlock()
		var img: Image = job[0]
		if max_width > 0 and img.get_width() > max_width:
			img.resize(max_width, maxi(1, img.get_height() * max_width / img.get_width()),
				Image.INTERPOLATE_BILINEAR)
		img.save_png(String(job[1]))
		_mutex.lock()
		_written += 1
		_mutex.unlock()
