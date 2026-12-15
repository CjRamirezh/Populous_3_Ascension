# A recording stand-in for the game, so the script VM can be exercised with no
# world at all. Used by tests/run_tests.gd::test_ai_vm, which runs all 58
# shipped campaign scripts against it.
#
# It is deliberately NOT a simulation. It answers `internal()` from a table the
# test sets up and files every `command()` under its token, so a test can ask
# "did this script issue ATTACK, and with what?" without any game existing. The
# point is to make the VM falsifiable on its own: a script that runs to
# completion here has had every opcode decoded, every operand consumed and
# every branch resolved.
extends "res://sim/AISim.gd"

# symbol -> value, consulted by internal(). Anything absent answers `default`.
var values: Dictionary = {}
var default: int = 0

# token -> Array of the arg lists it was called with, in order.
var calls: Dictionary = {}
# every DO in order: {token, name, args}
var log: Array = []
# symbol -> how many times it was read
var reads: Dictionary = {}

# token -> the value command() should return (the QUERY write-back).
var answers: Dictionary = {}


func internal(_player: int, symbol: int) -> int:
	reads[symbol] = int(reads.get(symbol, 0)) + 1
	return int(values.get(symbol, default))


func command(_player: int, token: int, name: String, args: Array) -> int:
	if not calls.has(token):
		calls[token] = []
	calls[token].append(args)
	log.append({"token": token, "name": name, "args": args})
	return int(answers.get(token, 0))


func clear() -> void:
	calls.clear()
	log.clear()
	reads.clear()


func tokens_used() -> Array:
	var out: Array = calls.keys()
	out.sort()
	return out


func count(token: int) -> int:
	return (calls[token] as Array).size() if calls.has(token) else 0
