extends Reference
# The host's player joins first (extensions/singletons/coop_service.gd): in character selection a
# remote player's hold to join counts only once a player of the host's machine is in, and until
# then it shows no progress and the screens say why (ui/coop_selection.gd). Part of the selection
# suite; sets up its own screen and puts the players back.

const CoopSelection := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/ui/coop_selection.gd"
)
const COOP_RESUME := "res://ui/menus/shop/coop_resume.tscn"
const KEYBOARD := 7  # CoopService.KEYBOARD_REMAPPED_DEVICE_ID
const BIT_ACCEPT := 1
const AIM := Vector2(0.0, -1.0)

var t: Node = null
var _input: Node = null


func run(test_mod: Node, together: Node):
	t = test_mod
	_input = together.input_sync
	var tree: SceneTree = t.get_tree()
	var players: Array = CoopService.connected_players.duplicate(true)
	var devices: Dictionary = _input.devices.duplicate()
	var listening: bool = CoopService.listening_for_inputs
	tree.change_scene(MenuData.character_selection_scene)
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	RunData.set_coop_run(true)
	CoopService.clear_coop_players()
	CoopService.listening_for_inputs = true
	CoopService.set_process_input(true)
	_input.devices[t.FAKE_PEER] = t.DEVICE
	_input._remote.erase(t.FAKE_PEER)  # other suites' sequence numbers would make ours stale
	_hold(false)  # a first packet with nothing held
	yield(tree, "idle_frame")
	for _i in 10:  # until the press (buffered) has started the hold
		_hold(true)
		yield(tree, "idle_frame")
		if CoopService._hold_timers.has(t.DEVICE):
			break
	t._check(CoopService._hold_timers.has(t.DEVICE), "host first: the remote player's hold started")
	CoopService._hold_timers[t.DEVICE] = CoopService.HOLD_DURATION
	for _i in 3:
		_hold(true)
		yield(tree, "idle_frame")
	t._check(
		not CoopService.is_device_assigned(t.DEVICE),
		"host first: a remote hold does not count before a local player joined"
	)
	yield(_check_blocked(tree.current_scene, together), "completed")
	# A frame as long as joining takes, which the game adds at once after the extension's level
	# (called alone here: the engine caps a real frame's delta well below HOLD_DURATION).
	var long_frame: float = CoopService.HOLD_DURATION + 1.0
	CoopService._process(long_frame)
	t._check(
		CoopService._hold_timers.get(t.DEVICE, 0.0) + long_frame < CoopService.HOLD_DURATION,
		"host first: a long frame does not complete the held-back hold either"
	)
	CoopService._hold_timers[t.DEVICE] = 0.0  # where the game's level would have left it
	var resume := Node.new()
	resume.filename = COOP_RESUME
	t._check(
		CoopService.bt_holds_wait(tree.current_scene) and not CoopService.bt_holds_wait(resume),
		"host first: only in character selection, not on the co-op resume screen (saved slots)"
	)
	resume.free()
	CoopService._add_player(KEYBOARD, CoopService.PlayerType.KEYBOARD_AND_MOUSE)
	var scene: Node = tree.current_scene
	together.menu_sync._scene = scene
	t._check(
		not together.menu_sync._state().has("host_first"),
		"host first: with the host's player in, the state clients copy no longer says so"
	)
	var progress := false
	var hold_until := OS.get_ticks_msec() + int(CoopService.HOLD_DURATION * 1000) + 300
	while OS.get_ticks_msec() < hold_until and not CoopService.is_device_assigned(t.DEVICE):
		_hold(true)
		yield(tree, "idle_frame")
		var wheel: Control = scene._get_coop_join_panels()[1]._coop_join_progress
		progress = progress or (CoopService.connection_progress.size() == 1 and wheel.visible)
	t._check(progress, "host first: with the host's player in, the remote hold shows its progress")
	t._check(
		(
			CoopService.get_remapped_player_device(0) == KEYBOARD
			and CoopService.get_remapped_player_device(1) == t.DEVICE
		),
		"host first: with the host's player in, the remote hold joins as player 2"
	)
	_hold(false)
	yield(tree, "idle_frame")
	_input.devices = devices
	CoopService.listening_for_inputs = listening
	CoopService.connected_players = players


# The remote player holds while nobody of this machine is in: no hold progress on the host's screen
# or in its state for clients, the host's screen asks its player to join first; a client's copy
# (what menu_puppet.gd sets for the state's host_first) says it waits for the host in every free
# slot and in place of the big hint, with no hold hint, until the host's player is in. The slots'
# hold hints themselves are not counted here: with nobody in, the game hides them whenever a hold
# runs (CoopJoinPanel.update_indicators), as this process's remote hold does. The client's copy in
# selection_screen_tests.gd has no hold of its own and checks them.
func _check_blocked(scene: Node, together: Node):
	var panels: Array = scene._get_coop_join_panels()
	t._check(
		CoopService._hold_timers.has(t.DEVICE) and CoopService.connection_progress.empty()
		and _wheels(panels) == 0,
		"host first: the held-back hold shows no progress on the host (%s)"
		% [CoopService.connection_progress]
	)
	together.menu_sync._scene = scene
	var state: Dictionary = together.menu_sync._state()
	t._check(
		state.get("host_first") == true and state.get("join") == [],
		"host first: the state for clients says so, with no hold progress (%s, %s)"
		% [state.get("host_first"), state.get("join")]
	)
	var hint: Control = scene._coop_join_instructions
	var center: Label = hint.get_parent().get_node_or_null(CoopSelection.CENTER_LABEL)
	t._check(
		center != null and center.is_visible_in_tree() and center.text == CoopSelection.HOST_TEXT
		and _shown(panels, "wait") == 0,
		"host first: the host's screen asks its player to join first, no slot says to wait %s"
		% [_seen(panels, center)]
	)
	CoopService.bt_remote_progress = []  # a client's copy of the host's screen
	CoopService.bt_remote_host_first = true
	yield(_holding(3), "completed")
	t._check(
		_shown(panels, "wait") == panels.size() and _shown(panels, "hint") == 0
		and _wheels(panels) == 0 and not hint.visible
		and center.is_visible_in_tree() and center.text == CoopSelection.WAIT_TEXT,
		"host first, client: every free slot and the big hint say it waits for the host, no hold"
		+ " hint, no progress"
	)
	CoopService.bt_remote_host_first = false
	yield(_holding(3), "completed")
	t._check(
		_shown(panels, "wait") == 0 and not center.visible
		and hint.visible == (RunData.get_player_count() == 0),
		"host first, client: once the host's player is in, no wait text, the big hint is back %s"
		% [_seen(panels, center)]
	)
	CoopService.bt_remote_progress = null
	CoopService._update_connection_progress()


# What the checks above look at, for a failure's message.
static func _seen(panels: Array, center: Label) -> Array:
	var shown: bool = center != null and center.is_visible_in_tree()
	return [
		_shown(panels, "hint"), _shown(panels, "wait"), shown, center.text if shown else "",
		RunData.get_player_count(), CoopService.connection_progress
	]


func _holding(frames: int):
	for _i in frames:
		_hold(true)
		yield(t.get_tree(), "idle_frame")


static func _wheels(panels: Array) -> int:
	var shown := 0
	for panel in panels:
		if panel._coop_join_progress.visible:
			shown += 1
	return shown


# The slots that show the game's hold hint ("hint") or the mod's wait text ("wait").
static func _shown(panels: Array, what: String) -> int:
	var shown := 0
	for panel in panels:
		var wait: Control = panel.get_node_or_null(CoopSelection.WAIT_LABEL)
		var waits: bool = wait != null and wait.is_visible_in_tree()
		var counted: bool = panel.instructions_visible if what == "hint" else waits
		if counted:
			shown += 1
	return shown


func _hold(accept: bool) -> void:
	t._send(_input, Vector2.ZERO, AIM if accept else Vector2.ZERO, BIT_ACCEPT if accept else 0)
