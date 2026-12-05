extends Reference
# Client: the left stick of the local pads as menu directions. The game turns the stick into ui_*
# actions only in InputService's echo, which a client does not run; this reads it the same way:
# axes 0 and 1 of the pads below InputService.MAX_DEVICE_COUNT, past its joystick_deadzone.
# An axis counts only once it has rested inside the deadzone since its pad connected. A device
# whose axis sits at an end by itself (a wheel, pedals, a throttle, a second virtual pad next to
# the real one, a pad that reports -1 until it is first moved) would otherwise hold a direction for
# the host the whole time, while the player's own game ignores it (an unassigned device's echo is
# a plain ui_* event that co-op screens do not read).

const AXES := [JOY_AXIS_0, JOY_AXIS_1]
const AXIS_NAMES := ["x", "y"]
# Before its first reading an axis reads 0. Readings of a pad that just connected count after this.
const SETTLE_MSEC := 100

var logger: Object = null  # its info_later(text) gets the log lines (InputSync)
var last_line := ""  # the last line logged, for the tests

var _rested := {}  # pad -> mask of AXES that were inside the deadzone since the pad connected
var _reported := {}  # pad -> mask of AXES logged as ignored
var _settle_until := {}  # pad -> OS.get_ticks_msec() before which its readings are not used
var _listed := {}  # pads logged this session (-1: "no pads")


func _init() -> void:
	Input.connect("joy_connection_changed", self, "_on_joy_connection_changed")


# A new session lists the pads in the log again.
func new_session() -> void:
	_listed.clear()


# The menu directions (ui_left / ui_right / ui_up / ui_down) the pads' sticks hold now, at most one
# per pad, x before y as in InputService._on_joystick_timer_timeout.
func directions() -> Array:
	var deadzone: float = InputService.joystick_deadzone
	var now := OS.get_ticks_msec()
	var pads := Input.get_connected_joypads()
	if pads.empty() and not _listed.has(-1):
		_listed[-1] = true
		_log("No pads connected")
	var held := []
	for pad in pads:
		if now < int(_settle_until.get(pad, 0)):
			continue
		if not _listed.has(pad):
			_listed[pad] = true
			_log(_describe(pad))
		if pad >= InputService.MAX_DEVICE_COUNT:
			continue
		for k in AXES.size():
			var value := Input.get_joy_axis(pad, AXES[k])
			if _counts(pad, k, value, deadzone) and abs(value) > deadzone:
				if k == 0:
					held.append("ui_right" if value > 0 else "ui_left")
				else:
					held.append("ui_down" if value > 0 else "ui_up")
				break
	return held


func _counts(pad: int, k: int, value: float, deadzone: float) -> bool:
	var bit := 1 << k
	var rested := int(_rested.get(pad, 0))
	if rested & bit:
		return true
	var reported := int(_reported.get(pad, 0))
	if abs(value) <= deadzone:
		_rested[pad] = rested | bit
		if reported & bit:
			_log("Pad %d axis %s rests now: its stick counts" % [pad, AXIS_NAMES[k]])
		return true
	if not (reported & bit):
		_reported[pad] = reported | bit
		_log(
			(
				"Pad %d (%s) axis %s at %.2f before it ever rested: ignored until it does"
				% [pad, Input.get_joy_name(pad), AXIS_NAMES[k], value]
			)
		)
	return false


func _describe(pad: int) -> String:
	var mapping := "SDL mapping" if Input.is_joy_known(pad) else "no SDL mapping (raw axes)"
	var line := (
		"Pad %d: %s, GUID %s, %s, axes %.2f %.2f"
		% [
			pad,
			Input.get_joy_name(pad),
			Input.get_joy_guid(pad),
			mapping,
			Input.get_joy_axis(pad, JOY_AXIS_0),
			Input.get_joy_axis(pad, JOY_AXIS_1),
		]
	)
	if pad >= InputService.MAX_DEVICE_COUNT:
		line += " (not read: the game reads pads 0 to %d)" % (InputService.MAX_DEVICE_COUNT - 1)
	return line


# Connected again or gone: its axes have to rest again, and it is listed again.
func _on_joy_connection_changed(pad: int, connected: bool) -> void:
	_rested.erase(pad)
	_reported.erase(pad)
	_listed.erase(pad)
	if connected:
		_settle_until[pad] = OS.get_ticks_msec() + SETTLE_MSEC
	else:
		_settle_until.erase(pad)


func _log(text: String) -> void:
	last_line = text
	if logger != null:
		logger.info_later(text)
