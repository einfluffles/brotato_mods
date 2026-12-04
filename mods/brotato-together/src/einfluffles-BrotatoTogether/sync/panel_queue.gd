extends Reference
# Work spread over frames: indices (a player's panel) that wait for a turn, one turn per frame,
# never in the idle frame (Engine.get_idle_frames) an index was queued in. The oldest waits least:
# by the frame it was queued in, then ascending index. An index already waiting keeps its place, so
# none starves while others are queued again. Knows nothing of what a turn does.

var _waiting := []  # [frame, index], ascending


func push(index: int, frame: int) -> void:
	if has(index):
		return
	var at := 0
	while at < _waiting.size() and _before(_waiting[at], frame, index):
		at += 1
	_waiting.insert(at, [frame, index])


# The index whose turn it is in frame, else -1 (none waits, or the oldest came in this frame).
func next(frame: int) -> int:
	if _waiting.empty() or _waiting[0][0] == frame:
		return -1
	return pop()


# The oldest index whatever the frame, else -1.
func pop() -> int:
	return -1 if _waiting.empty() else _waiting.pop_front()[1]


func has(index: int) -> bool:
	for entry in _waiting:
		if entry[1] == index:
			return true
	return false


func erase(index: int) -> void:
	for i in _waiting.size():
		if _waiting[i][1] == index:
			_waiting.remove(i)
			return


func size() -> int:
	return _waiting.size()


func clear() -> void:
	_waiting = []


static func _before(entry: Array, frame: int, index: int) -> bool:
	return entry[0] < frame or (entry[0] == frame and entry[1] < index)
