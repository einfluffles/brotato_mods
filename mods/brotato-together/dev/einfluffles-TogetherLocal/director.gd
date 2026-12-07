extends Node
# The scenario director of one local-play instance: commands as JSON files in <dir>/control/,
# handled one at a time in the order of their file names, each answered in <dir>/out/<id>.json.
# tools\play-local.ps1 writes them (-Screenshot, -Key, -Do, -Scenario, and the link's -Profile,
# -FailSession, -FailSend, -Stall): the one control mechanism of an instance. A scenario
# (scenario_runner.gd, scenarios.gd) runs its commands through execute(), from the command
# "scenario" or, in tools/check-pair.sh's headless games, from the start. Docs:
# docs/implementation.md, "Local play (dev mod)", director.
#
# A command: {"cmd": "<name>", ...}; its id is the file's name without .json. The answer:
# {"id", "cmd", "ok", "error", "msec", "result", "state"} (state: menu_driver.gd's snapshot with the
# lobby). Menus are driven as a player drives them (menu_driver.gd): keys through Input, buttons by
# focus and accept. The link commands (set_profile, fail_session, fail_send, stall) act on what
# this game sends, through the emulator (steam_emulator.gd, link.gd).

const MenuDriver := preload("res://mods-unpacked/einfluffles-TogetherLocal/menu_driver.gd")
const LinkProfiles := preload("res://mods-unpacked/einfluffles-TogetherLocal/link_profiles.gd")
const ScenarioRunner := preload(
	"res://mods-unpacked/einfluffles-TogetherLocal/scenario_runner.gd"
)
const Compat := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/compat.gd")
const BattleScene := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/battle_scene.gd"
)
const LOBBY_FRAME := "BrotatoTogetherLobbyFrame"  # ui/lobby_frame.gd's NODE_NAME
const POLL_SEC := 0.1
const WAIT_SEC := 30.0  # default timeout of the commands that wait
const POACH_KILLS := 100000  # debug poacher_zones: kills in an area its bonus takes
const POACH_OFFSET := Vector2(60, -30)  # debug poach: the kill, inside the area
const RESERVED := ["id", "cmd", "timeout_sec"]
const COMMANDS := [
	"screenshot", "press", "button", "wait_for", "query", "host_lobby", "join", "invite", "leave",
	"kick", "quit", "set_profile", "fail_session", "fail_send", "stall", "debug", "language",
	"mod_version", "mods", "mod_config", "call", "text", "scenario", "joypad"
]
const DIRECTOR_CONFIG := "director"  # mod_config's Mod Loader config

var local: Node = null  # mod_main.gd of the dev mod
var dir := ""
var driver = null  # menu_driver.gd
var done := 0
var last := ""  # "<id> <cmd> ok|failed"
var shots := 0
var peer_ready_count := 0  # the session's peer_ready signals so far
var runner = null  # scenario_runner.gd while a scenario runs
var headless := OS.get_name() == "Server"  # Godot's headless build (tools/check-pair.sh)

var _left := 0.0
var _busy := false
var _real_mod_version := ""  # the manifest's, before mod_version changed it
var _real_versions := {}  # mod id -> the manifest's version, before mods changed it
var _added_mods := []  # the mod ids mods added to the Mod Loader's data


func _init(local_mod: Node, instance_dir: String) -> void:
	local = local_mod
	dir = instance_dir.replace("\\", "/")
	name = "Director"


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS
	if headless:
		# The flush below comes first in the frame, as a desktop build's does: code that polls
		# Input.is_action_just_pressed (the mod's client pause, PauseControl) sees a key's frame.
		process_priority = -1000
	driver = MenuDriver.new(get_tree())
	var folder := Directory.new()
	for sub in ["control", "out", "shots"]:
		folder.make_dir_recursive(dir.plus_file(sub))
	var together := get_node_or_null(local.TOGETHER_PATH)
	var session = together.get("session") if together != null else null
	if session != null:
		session.connect("peer_ready", self, "_on_peer_ready")


func _process(delta: float) -> void:
	if headless:  # desktop platforms flush parsed input events every frame, the headless one never
		Input.flush_buffered_events()
	if _busy or dir == "":
		return
	_left -= delta
	if _left > 0.0:
		return
	_left = POLL_SEC
	var file := next_command()
	if file != "":
		_busy = true
		_handle(file)


# The first command file in name order ("" when none waits).
func next_command() -> String:
	var folder := Directory.new()
	if folder.open(dir.plus_file("control")) != OK:
		return ""
	var names := []
	folder.list_dir_begin(true, true)
	var entry := folder.get_next()
	while entry != "":
		if not folder.current_is_dir() and entry.ends_with(".json"):
			names.append(entry)
		entry = folder.get_next()
	folder.list_dir_end()
	if names.empty():
		return ""
	names.sort()
	return names[0]


# Parses a command file's text: [command dictionary, error text].
static func parse(text: String, id: String) -> Array:
	var parsed := JSON.parse(text)
	if parsed.error != OK or typeof(parsed.result) != TYPE_DICTIONARY:
		return [{"id": id}, "not a JSON object"]
	var command: Dictionary = parsed.result
	command["id"] = str(command.get("id", id))
	if typeof(command.get("cmd")) != TYPE_STRING or not command.cmd in COMMANDS:
		return [command, "unknown cmd '%s' (one of %s)" % [command.get("cmd"), COMMANDS]]
	return [command, ""]


func _handle(file: String) -> void:
	var path := dir.plus_file("control").plus_file(file)
	var text := ""
	var reader := File.new()
	if reader.open(path, File.READ) == OK:
		text = reader.get_as_text()
		reader.close()
	Directory.new().remove(path)
	var parsed := parse(text, file.get_basename())
	var command: Dictionary = parsed[0]
	var answer := {}
	if parsed[1] == "":
		answer = yield(execute(command), "completed")
	else:
		yield(get_tree(), "idle_frame")
		answer = {"id": command.id, "cmd": command.get("cmd", ""), "ok": false, "error": parsed[1]}
		answer["msec"] = 0
		answer["state"] = state()
		_count(answer)
	write_answer(answer)
	_busy = false
	var result = answer.get("result")
	if answer.ok and (answer.cmd == "quit" or result is Dictionary and result.get("quit", false)):
		quit_game()


# Runs one parsed command: the command files' way in and the scenario runner's. Yields; the
# result is the answer (id, cmd, ok, error, msec, result, state).
func execute(command: Dictionary):
	var started := OS.get_ticks_msec()
	local.log_info("Director: %s %s" % [command.id, _describe(command)])
	var outcome = yield(call("_cmd_" + command.cmd, command), "completed")
	var answer := {"id": command.id, "cmd": command.cmd, "ok": outcome[0] == ""}
	answer["error"] = outcome[0]
	answer["result"] = outcome[1]
	answer["msec"] = OS.get_ticks_msec() - started
	answer["state"] = state()
	_count(answer)
	return answer


func _count(answer: Dictionary) -> void:
	done += 1
	last = "%s %s %s" % [answer.id, answer.cmd, "ok" if answer.ok else "failed"]
	if not answer.ok:
		local.log_info("Director: %s failed: %s" % [answer.id, answer.error])


# A scenario from the start (BT_LOCAL_SCENARIO, tools/check-pair.sh): no command files meanwhile;
# afterwards the game closes. peers empty: the default ones.
func run_scenario_and_quit(scenario: String, run: String, peers: Array) -> void:
	_busy = true
	var command := {"id": "scenario-%s" % run.validate_node_name(), "cmd": "scenario"}
	command["name"] = scenario
	command["run"] = run
	if not peers.empty():
		command["peers"] = peers
	var answer = yield(execute(command), "completed")
	write_answer(answer)
	quit_game()


# Closes the game as its window's close button does: the others see it leave.
func quit_game() -> void:
	get_tree().notification(MainLoop.NOTIFICATION_WM_QUIT_REQUEST)


static func _describe(command: Dictionary) -> String:
	var parts := [command.cmd]
	for key in command:
		if not key in ["id", "cmd"]:
			parts.append("%s=%s" % [key, command[key]])
	return " ".join(parts)


func write_answer(answer: Dictionary) -> void:
	var path := dir.plus_file("out").plus_file(str(answer.id).validate_node_name() + ".json")
	var file := File.new()
	if file.open(path + ".tmp", File.WRITE) != OK:
		return
	file.store_string(JSON.print(answer, "  "))
	file.close()
	Directory.new().rename(path + ".tmp", path)


# The snapshot of the screen with the lobby as the transport has it.
func state() -> Dictionary:
	var snapshot: Dictionary = driver.snapshot()
	var transport: Node = local.transport
	var lobby := {"in": false, "is_host": false, "members": 0, "id": 0}
	if transport != null and transport.is_active():
		lobby = {
			"in": true,
			"is_host": transport.is_host(),
			"members": transport.members.size() + 1,  # the transport lists the others only
			"id": transport.lobby_id,
		}
	var lobby_menu := _lobby_menu()
	lobby["details"] = lobby_menu.details_text() if lobby_menu != null else ""
	lobby["tag"] = str(transport.get("_lobby_tag")) if transport != null else ""
	snapshot["lobby"] = lobby
	snapshot["session"] = _session_state()
	snapshot["store"] = _store_state()
	snapshot["role"] = local.role
	snapshot["dlcs"] = dlc_state()
	snapshot["ref"] = OS.get_environment("BT_LOCAL_REF")  # the other build this game runs, or ""
	if snapshot.scene == "title_screen":
		snapshot["frame_texts"] = _frame_texts()
	return snapshot


# What the title screen's lobby frame (ui/lobby_frame.gd) shows: the text of each visible label
# and button in it, translated as the control draws it. A text that is a key (BT_...) means the
# mod's translations did not load. Empty without the frame (not in a lobby).
func _frame_texts() -> Array:
	var texts := []
	var scene := get_tree().current_scene
	var frame: Node = scene.find_node(LOBBY_FRAME, true, false) if scene != null else null
	if frame == null:
		return texts
	var pending := [frame]
	while not pending.empty():
		var node: Node = pending.pop_back()
		if node is CanvasItem and not node.visible:
			continue
		if (node is Label or node is Button) and node.text != "":
			texts.append(tr(node.text))
		pending += node.get_children()
	return texts


# The mod's session as the scenarios check it: ready peers (the handshake done), peer_ready
# signals so far (a handshake each, then one per full resync), the lobby error the player was
# shown last (a rejection, a kick, the host gone), this game's mod version and other mods (Compat).
func _session_state() -> Dictionary:
	var together := get_node_or_null(local.TOGETHER_PATH)
	var session = together.get("session") if together != null else null
	var ready := 0
	if session != null:
		for steam_id in session.peers:
			if session.peers[steam_id].ready:
				ready += 1
	return {
		"ready": ready,
		"peer_ready": peer_ready_count,
		"error": local.lobby_error(),
		"mod_version": Compat.mod_version(),
		"mods": local_mods(),
	}


# Compat.local_mods, {} with a build before it (-ClientRef, -HostRef).
static func local_mods() -> Dictionary:
	for method in Compat.get_script_method_list():
		if method.name == "local_mods":
			return Compat.local_mods()
	return {}


# The client's RunStore (sync/run_store.gd): run states built on RunApply's fast path (partial),
# the full way (fallbacks, the last one's why), found unlike a whole deserialize (mismatches), and
# players deserialized inside partial ones (players_rebuilt, the last one's why).
func _store_state() -> Dictionary:
	var together := get_node_or_null(local.TOGETHER_PATH)
	var shop_sync = together.get("shop_sync") if together != null else null
	var store = shop_sync.get("run_store") if shop_sync is Object else null
	if not store is Object:
		return {}
	var counts := {}
	for key in [
		"partial", "fallbacks", "mismatches", "last_fallback", "players_rebuilt", "last_rebuilt"
	]:
		counts[key] = store.get(key)
	return counts


func _on_peer_ready(_steam_id: int) -> void:
	peer_ready_count += 1


# The DLCs of this game: owned (DebugService.owned_dlc_ids, which the local build asks), available
# (ProgressData.available_dlc_ids: owned plus what the host lends, session/dlc_borrow.gd), borrowed.
static func dlc_state() -> Dictionary:
	var owned: Array = DebugService.owned_dlc_ids.duplicate()
	var available: Array = ProgressData.available_dlc_ids.duplicate()
	var borrowed := []
	for dlc_id in available:
		if not dlc_id in owned:
			borrowed.append(dlc_id)
	return {"owned": owned, "available": available, "borrowed": borrowed}


func _lobby_menu() -> Node:
	return get_node_or_null(local.TOGETHER_PATH + "/LobbyMenu")


func _timeout(command: Dictionary) -> float:
	var value = command.get("timeout_sec", WAIT_SEC)
	return float(value) if typeof(value) in [TYPE_INT, TYPE_REAL] else WAIT_SEC


# Yields until state() has every value of `wanted` or the time is up: [error, state].
func _wait(wanted: Dictionary, timeout_sec: float):
	yield(get_tree(), "idle_frame")  # a caller yields on it: it must yield once
	var until := OS.get_ticks_msec() + int(timeout_sec * 1000.0)
	while true:
		var now := state()
		if MenuDriver.matches(now, wanted):
			return ["", now]
		if OS.get_ticks_msec() >= until:
			return ["timed out after %s s waiting for %s" % [timeout_sec, wanted], now]
		yield(get_tree(), "idle_frame")


# --- Commands: each yields at least once and gives [error ("" when done), result] ---


func _cmd_screenshot(command: Dictionary):
	var path := _shot_path(str(command.get("name", "shot-%d" % (shots + 1))))
	var error = yield(driver.screenshot(path), "completed")
	if error != OK:
		return ["screenshot failed (error %s)" % error, {}]
	shots += 1
	return ["", {"path": path}]


func _cmd_press(command: Dictionary):
	var code := 0
	var what := ""
	if command.has("action"):
		what = str(command.action)
		code = MenuDriver.action_scancode(what)
	else:
		what = str(command.get("key", ""))
		code = MenuDriver.scancode_of(what)
	if code == 0:
		yield(get_tree(), "idle_frame")
		return ["no key for '%s'" % what, {}]
	var times := int(command.get("times", 1))
	var hold := int(command.get("hold_ms", 0))
	var result := {"key": OS.get_scancode_string(code), "held_msec": 0}
	# While the key is held (a join's progress): a screenshot (shot) or the screen's state (probe).
	if command.has("shot") or command.has("probe_ms"):
		var started := OS.get_ticks_msec()
		driver.press(code, hold)  # runs on by itself
		var into := int(command.get("probe_ms", command.get("shot_ms", hold * 0.5)))
		while OS.get_ticks_msec() < started + into:
			yield(get_tree(), "idle_frame")
		if command.has("probe_ms"):
			result["probe"] = state()
		if command.has("shot"):
			var path := _shot_path(str(command.shot))
			var error = yield(driver.screenshot(path), "completed")
			if error == OK:
				shots += 1
				result["path"] = path
		# Each yield of a coroutine makes a new state object: wait for its time instead.
		var ends: int = started + max(hold, MenuDriver.KEY_MIN_MSEC) + MenuDriver.RELEASE_MSEC
		while OS.get_ticks_msec() < ends:
			yield(get_tree(), "idle_frame")
		result.held_msec = OS.get_ticks_msec() - started
		var shot_failed: bool = command.has("shot") and not result.has("path")
		return ["the screenshot failed" if shot_failed else "", result]
	for _i in max(1, times):
		result.held_msec = yield(driver.press(code, hold), "completed")
	return ["", result]


func _shot_path(shot: String) -> String:
	return dir.plus_file("shots").plus_file(shot.validate_node_name() + ".png")


func _cmd_button(command: Dictionary):
	var path = yield(
		driver.press_button(str(command.get("name", "")), str(command.get("text", ""))), "completed"
	)
	if path == "":
		return ["no such button shown: %s" % _describe(command), {}]
	return ["", {"path": path}]


func _cmd_wait_for(command: Dictionary):
	var wanted := {}
	for key in command:
		if not key in RESERVED:
			wanted[key] = command[key]
	var outcome = yield(_wait(wanted, _timeout(command)), "completed")
	return [outcome[0], {}]


func _cmd_query(_command: Dictionary):
	yield(get_tree(), "idle_frame")
	return ["", {}]


func _cmd_host_lobby(command: Dictionary):
	var lobby_menu := _lobby_menu()
	if lobby_menu == null or local.role != "host":
		yield(get_tree(), "idle_frame")
		return ["only the host's game hosts", {}]
	if not local.transport.is_active():
		lobby_menu.host()  # what the title screen's Host lobby and the lobby page do
	var wanted := {"lobby.in": true, "lobby.is_host": true}
	var outcome = yield(_wait(wanted, _timeout(command)), "completed")
	return [outcome[0], {"lobby": outcome[1].lobby.id}]


# A client accepts the host's invite (Steam's overlay or Join game): join_requested.
func _cmd_join(command: Dictionary):
	var wire = local.wire
	var lobby_id := int(command.get("lobby", 0))
	if lobby_id == 0 and wire != null and not wire.host_lobbies.empty():
		lobby_id = int(wire.host_lobbies[0])
	if local.role != "client" or lobby_id == 0:
		yield(get_tree(), "idle_frame")
		return ["no lobby to join (role %s)" % local.role, {}]
	local.emulator.fire_join_requested(lobby_id, local.emulator.lobby_owner(lobby_id))
	if command.get("wait", true) == false:  # a join that may be refused: the caller looks
		yield(get_tree(), "idle_frame")
		return ["", {"lobby": lobby_id}]
	var wanted := {"lobby.in": true, "lobby.id": lobby_id}
	var outcome = yield(_wait(wanted, _timeout(command)), "completed")
	return [outcome[0], {"lobby": lobby_id}]


func _cmd_invite(_command: Dictionary):
	var lobby_menu := _lobby_menu()
	yield(get_tree(), "idle_frame")
	if lobby_menu == null or not local.transport.is_active():
		return ["no lobby to invite to", {}]
	lobby_menu.invite()  # every client's game gets an accepted invite (mod_main.gd)
	return ["", {}]


func _cmd_leave(command: Dictionary):
	var lobby_menu := _lobby_menu()
	if lobby_menu == null or not local.transport.is_active():
		yield(get_tree(), "idle_frame")
		return ["not in a lobby", {}]
	lobby_menu.leave()  # Leave lobby, on the title screen's frame and the lobby page
	var outcome = yield(_wait({"lobby.in": false}, _timeout(command)), "completed")
	return [outcome[0], {}]


# Host: removes the player `peer` (a steam id; default: every other member) as the lobby page's
# kick button does (Session.kick), then waits until the transport no longer lists it.
func _cmd_kick(command: Dictionary):
	var lobby_menu := _lobby_menu()
	var transport: Node = local.transport
	if lobby_menu == null or transport == null or not transport.is_active() or not transport.is_host():
		yield(get_tree(), "idle_frame")
		return ["only the host's game in a lobby kicks", {}]
	var ids := [int(command.peer)] if command.has("peer") else transport.members.duplicate()
	if ids.empty():
		yield(get_tree(), "idle_frame")
		return ["nobody to kick", {}]
	for steam_id in ids:
		lobby_menu.kick(steam_id)
	var until := OS.get_ticks_msec() + int(_timeout(command) * 1000.0)
	while true:
		yield(get_tree(), "idle_frame")
		var left := []
		for steam_id in ids:
			if steam_id in transport.members:
				left.append(steam_id)
		if left.empty():
			return ["", {"kicked": ids}]
		if OS.get_ticks_msec() >= until:
			return ["still members after %s s: %s" % [_timeout(command), left], {"kicked": ids}]


# This game's brotato:together version (the manifest's version_number, which HELLO carries) is
# `version` from now on, as a game with another build would have it; "" gives back the real one.
func _cmd_mod_version(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var mod_data = ModLoaderMod.get_mod_data(Compat.MOD_ID)
	if mod_data == null or mod_data.manifest == null:
		return ["brotato:together is not loaded", {}]
	if _real_mod_version == "":
		_real_mod_version = str(mod_data.manifest.version_number)
	var version := str(command.get("version", ""))
	mod_data.manifest.version_number = version if version != "" else _real_mod_version
	local.log_info("brotato:together version now %s (director)" % Compat.mod_version())
	return ["", {"mod_version": Compat.mod_version(), "real": _real_mod_version}]


# This game's other mods (Compat.local_mods, which HELLO carries) from now on, as a game with
# other mods would have them: `mods` (mod id -> version) gives a mod it has that version and adds
# one it lacks to the Mod Loader's data; {} gives back the real ones.
func _cmd_mods(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var mods = command.get("mods", {})
	if typeof(mods) != TYPE_DICTIONARY:
		return ["mods is not an object: %s" % [mods], {}]
	for mod_id in mods:
		var parts: Array = str(mod_id).split("-", true, 1)
		var valid: bool = parts.size() == 2 and mod_id != Compat.MOD_ID
		for part in parts:
			valid = valid and ModManifest.is_name_or_namespace_valid(part, true)
		if not valid:
			return ["not another mod's id: '%s'" % mod_id, {}]
	var all: Dictionary = ModLoaderMod.get_mod_data_all()
	for mod_id in _added_mods:
		all.erase(mod_id)
	for mod_id in _real_versions:
		all[mod_id].manifest.version_number = _real_versions[mod_id]
	_added_mods.clear()
	_real_versions.clear()
	for mod_id in mods:
		if not all.has(mod_id):
			all[mod_id] = _added_mod(mod_id)
			_added_mods.append(mod_id)
		else:
			_real_versions[mod_id] = all[mod_id].manifest.version_number
		all[mod_id].manifest.version_number = str(mods[mod_id])
	local.log_info("Other mods now %s (director)" % [local_mods()])
	return ["", {"mods": local_mods(), "added": _added_mods}]


# This game's Mod Loader config of the mod `mod` from now on, as a player picks one in the mod
# options: `data` as the config "director" (made the first time); {} gives back the default and
# deletes the director's config.
func _cmd_mod_config(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var mod_id := str(command.get("mod", ""))
	var mod_data = ModLoaderStore.mod_data.get(mod_id)
	var configs: Dictionary = mod_data.configs if mod_data != null else {}
	if not configs.has(ModLoaderConfig.DEFAULT_CONFIG_NAME):
		return ["no config of the mod '%s'" % mod_id, {}]
	var data = command.get("data", {})
	if typeof(data) != TYPE_DICTIONARY:
		return ["data is not an object: %s" % [data], {}]
	var config = configs[ModLoaderConfig.DEFAULT_CONFIG_NAME]
	if data.empty() and configs.has(DIRECTOR_CONFIG):
		ModLoaderConfig.delete_config(configs[DIRECTOR_CONFIG])
	elif configs.has(DIRECTOR_CONFIG):
		configs[DIRECTOR_CONFIG].data = data
		config = ModLoaderConfig.update_config(configs[DIRECTOR_CONFIG])
	elif not data.empty():
		config = ModLoaderConfig.create_config(mod_id, DIRECTOR_CONFIG, data)
	if config == null:
		return ["the Mod Loader refused the config %s" % [data], {}]
	ModLoaderConfig.set_current_config(config)
	local.log_info("%s's config now %s (director)" % [mod_id, config.name])
	return ["", {"config": config.name, "data": config.data}]


# A static function of a loaded mod's script (`script`: its res://mods-unpacked/ path, `method`,
# `args`): what a scenario asks of another mod without a preload here, which would need that mod
# in every game. The result's `value` is what it returned.
func _cmd_call(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var path := str(command.get("script", ""))
	var method := str(command.get("method", ""))
	var args = command.get("args", [])
	if not path.begins_with("res://mods-unpacked/") or not ResourceLoader.exists(path):
		return ["no mod script '%s'" % path, {}]
	if typeof(args) != TYPE_ARRAY:
		return ["args is not a list: %s" % [args], {}]
	var script = load(path)
	var found := false
	if script is Script:
		for listed in script.get_script_method_list():
			found = found or listed.name == method
	if not found:
		return ["%s has no function '%s'" % [path, method], {}]
	return ["", {"value": script.callv(method, args)}]


static func _added_mod(mod_id: String) -> ModData:
	var parts := mod_id.split("-", true, 1)
	var godot := {
		"authors": [], "compatible_mod_loader_version": ["6.3.0"], "compatible_game_version": []
	}
	var mod_data := ModData.new()
	mod_data.dir_name = mod_id
	mod_data.manifest = ModManifest.new(
		{
			"name": parts[1],
			"namespace": parts[0],
			"version_number": "1.0.0",
			"website_url": "",
			"description": "Added by the local-play director",
			"dependencies": [],
			"extra": {"godot": godot},
		}
	)
	return mod_data


# A scenario (scenarios.gd) with the other games of the session, each running its own part in
# step with them (scenario_runner.gd): `name`, `run` (the exchange's id, the same for every game),
# `peers` (the instances, default host and client1), `shots` (a screenshot after each step).
# Fails when the scenario does; the result has its lines.
func _cmd_scenario(command: Dictionary):
	var scenario_name := str(command.get("name", ""))
	var peers: Array = command.get("peers", ScenarioRunner.DEFAULT_PEERS)
	runner = ScenarioRunner.new(self, scenario_name, str(command.get("run", "")), peers)
	runner.shots = bool(command.get("shots", false))
	if command.has("timeout_sec"):
		runner.limit_sec = _timeout(command)
	var error = yield(runner.run(), "completed")
	var result := {"passed": error == "", "lines": runner.lines, "shots": runner.shot_paths}
	result["quit"] = runner.quits
	runner = null
	return [error, result]


func _cmd_quit(_command: Dictionary):
	yield(get_tree(), "idle_frame")
	return ["", {}]


# The link profile from now on (link_profiles.gd: lan, relay-good, relay-typical, bad, stall;
# none: no latency at all); what is on its way keeps its time. The result has the link's status.
func _cmd_set_profile(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var profile := str(command.get("name", ""))
	if not local.emulator.set_profile(profile):
		var known := ", ".join(LinkProfiles.NAMES + ["none"])
		return ["unknown link profile '%s' (known: %s)" % [profile, known], {}]
	local.log_info("Link profile %s (director)" % profile)
	return ["", {"profile": profile, "link": local.emulator.link_status()}]


# Steam reports the session with a peer as failed: with the one `peer` names, or every live one
# (Steam's end `reason`, default 5003; at both ends unless `both` is false). The next send opens
# a new session.
func _cmd_fail_session(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var emulator = local.emulator
	var reason := int(command.get("reason", 0))
	if reason <= 0:
		reason = emulator.END_MISC_TIMEOUT
	var debug := str(command.get("debug", "failed on command (director)"))
	var both := bool(command.get("both", true))
	var peers := []
	if command.has("peer"):
		peers.append(int(command.peer))
		emulator.fail_session(peers[0], reason, debug, both)
	elif emulator.fail_sessions(reason, debug, both) == 0:
		return ["no session to fail", {}]
	local.log_info("Sessions failed, reason %d (director)" % reason)
	return ["", {"peers": peers, "reason": reason}]


# The next `count` (default 1) reliable sends fail with LimitExceeded, as when Steam's send buffer
# is full: on the host, the mod's Session then runs a full resync.
func _cmd_fail_send(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var count := int(command.get("count", 0))
	if count <= 0:
		count = 1
	local.emulator.fail_next_sends(count)
	local.log_info("The next %d reliable send(s) fail with LimitExceeded (director)" % count)
	return ["", {"count": count}]


# Nothing this game sends moves for `msec` (a stall of the line or of Steam); the queues keep it.
func _cmd_stall(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var msec := int(command.get("msec", 0))
	if msec <= 0:
		return ["stall needs msec > 0", {}]
	local.emulator.stall(msec)
	local.log_info("Link stalled for %d ms (director)" % msec)
	return ["", {"msec": msec}]


# Test settings of the game's own DebugService (host): invulnerable, wave_sec (the next waves'
# length), and in a run xp, gold and weapons for every player, wave (RunData.current_wave: in a
# wave, the shop after it is that wave's), dig sites and hunting areas (_debug_dig_sites), the
# background (_set_background).
func _cmd_debug(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var applied := {}
	if command.has("invulnerable"):
		DebugService.invulnerable = bool(command.invulnerable)
		RunData.invulnerable = DebugService.invulnerable
		applied["invulnerable"] = DebugService.invulnerable
	if command.has("wave_sec"):
		DebugService.custom_wave_duration = int(command.wave_sec)
		applied["wave_sec"] = DebugService.custom_wave_duration
	for key in ["xp", "gold"]:
		if command.has(key) and RunData.get_player_count() > 0:
			for p in RunData.get_player_count():
				if key == "xp":
					RunData.add_xp(int(command[key]), p)
				else:
					RunData.add_gold(int(command[key]), p)
			applied[key] = int(command[key])
	if command.has("weapons"):
		var given = _give_weapons(command.weapons)
		if given is String:
			return [given, {}]
		applied["weapons"] = given
	if command.has("wave") and RunData.get_player_count() > 0:
		RunData.current_wave = int(command.wave)
		applied["wave"] = RunData.current_wave
	_debug_dig_sites(command, applied)
	_debug_panels(command, applied)
	if command.has("background"):
		var found := _set_background(str(command.background))
		if found == "":
			return ["no background '%s'" % command.background, {}]
		applied["background"] = found
	if applied.empty():
		var names := (
			"invulnerable, wave_sec, xp, gold, weapons, wave, dig_sites, dig, poacher_zones, poach,"
			+ " go, panels, background"
		)
		return ["nothing to set (%s)" % names, {}]
	return ["", applied]


# debug's panels: that many area telegraphs in a wave, made in code as Kozmik's solar wind makes
# its burning wall (a Panel with an inline StyleBoxFlat in a Node2D, in the fire puddles'
# container), side by side, for the FX mirror to take.
func _debug_panels(command: Dictionary, applied: Dictionary) -> void:
	var main := get_tree().current_scene
	var container = main.get("_fire_puddles_container") if main != null else null
	if not command.has("panels") or not container is Node:
		return
	for i in int(command.panels):
		var holder := Node2D.new()
		var panel := Panel.new()
		var style := StyleBoxFlat.new()
		style.bg_color = Color(1.0, 0.34, 0.08, 0.24)
		style.border_color = Color(1.0, 0.62, 0.16, 0.90)
		style.set_border_width_all(3)
		style.set_corner_radius_all(i)  # one template each
		panel.add_stylebox_override("panel", style)
		panel.rect_position = Vector2(-600 + 200 * i, -300)
		panel.rect_size = Vector2(170, 600)
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		holder.add_child(panel)
		container.add_child(holder)
	applied["panels"] = int(command.panels)


# debug's dig_sites (that many sites from the next wave on, the Archaeologist's periodic effect
# on player 1), dig (player 1 on a site that is all but dug up), poacher_zones (that many of the
# Poacher's hunting areas for player 1 from the next wave on, so many kills apart that no kill
# moves one), poach (a bonus kill in player 1's area, as Enemy.die signals it: the poacher mark at
# the kill, the area's flash, then the area moves) and go (every player's Go in the co-op shop).
func _debug_dig_sites(command: Dictionary, applied: Dictionary) -> void:
	var scene := get_tree().current_scene
	if command.has("dig_sites") and RunData.get_player_count() > 0:
		var sites := [[int(command.dig_sites), 1]]
		RunData.players_data[0].effects[Keys.dig_sites_every_x_waves_hash] = sites
		applied["dig_sites"] = int(command.dig_sites)
	if command.has("dig") and scene != null and scene.get("_players") is Array:
		for site in BattleScene.dig_sites(scene):
			if not site.dug_up:
				site.progress = site.dig_time - 0.3
				scene._players[0].global_position = site.global_position
				applied["dig"] = true
				break
	if command.has("poacher_zones") and RunData.get_player_count() > 0:
		var zones := []
		for _i in int(command.poacher_zones):
			zones.append([Keys.stat_percent_damage_hash, POACH_KILLS, 3, 1, 0, 0])
		RunData.players_data[0].effects[Keys.gain_stat_for_killed_enemies_in_zone_hash] = zones
		applied["poacher_zones"] = zones.size()
	if command.has("poach") and scene != null:
		for zone in BattleScene.poacher_zones(scene):
			if zone.player_index == 0:
				var kill_at: Vector2 = zone.global_position + POACH_OFFSET
				RunData.emit_signal("poacher_enemy_killed_in_zone", 0, kill_at)
				RunData.emit_signal("poacher_bonus_gained", 0, kill_at)
				applied["poach"] = true
				break
	if command.has("go") and scene != null and scene.has_method("_on_GoButton_pressed"):
		for p in RunData.get_player_count():
			if not scene._player_pressed_go_button[p]:
				scene._on_GoButton_pressed(p)
		applied["go"] = true


# debug's background: the run's background (its name, e.g. bg_jungle_1, any case) from the next
# wave on, with its decor (the jungle's ferns). Returns the name, "" for none of that name.
func _set_background(name: String) -> String:
	for background in ItemService.backgrounds:
		if background.name.to_lower() == name.to_lower():
			RunData.current_background = background
			return background.name
	return ""


# weapons: ids (an array, or one string with commas), added to every player's run and, in a wave,
# to the player's node at once (Player.add_weapon), as a wave's start does.
func _give_weapons(ids):
	if ids is String:
		ids = ids.split(",", false)
	var main := get_tree().current_scene
	var players = main.get("_players") if main != null else null
	var given := []
	for id in ids:
		var data = null
		for weapon in ItemService.weapons:
			if weapon.my_id == id:
				data = weapon
		if data == null:
			return "no weapon '%s'" % id
		for p in RunData.get_player_count():
			var taken = RunData.add_weapon(data, p)
			if players is Array and p < players.size() and is_instance_valid(players[p]):
				players[p].add_weapon(taken, RunData.get_player_weapons(p).size() - 1)
		given.append(id)
	return given


# The options' language choice (menu_options.gd calls the same).
func _cmd_language(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var locale := str(command.get("locale", ""))
	if not locale in ProgressData.languages:
		return ["no language '%s' (one of %s)" % [locale, ProgressData.languages], {}]
	ProgressData.change_language(locale)
	return ["", {"locale": TranslationServer.get_locale()}]


# What this game shows for the translation key `key` with `args` ({0}, {1}, ...) in its language
# now (the game's Text.text, as the mods call it): a scenario's expected text in another game's
# language. Fails for a key no translation has.
func _cmd_text(command: Dictionary):
	yield(get_tree(), "idle_frame")
	var key := str(command.get("key", ""))
	var args = command.get("args", [])
	var text: String = Text.text(key, args if args is Array else [args])
	if text == key:
		return ["no text for '%s'" % key, {}]
	return ["", {"text": text, "locale": TranslationServer.get_locale()}]


# The gamepads as this game sees them (joypad_filter.gd). With `connect` (true / false) first a pad
# reported to the engine as a driver reports one: `device` (0), `name`, `guid` (XInput's by
# default). No input comes from such a pad; it shows what the filter does with a connection.
func _cmd_joypad(command: Dictionary):
	if command.has("connect"):
		var device := int(command.get("device", 0))
		var pad_name := str(command.get("name", "Director pad"))
		var guid := str(command.get("guid", "__XINPUT_DEVICE__"))
		var connected := bool(command.connect)
		if not connected:
			pad_name = ""
			guid = ""
		Input.joy_connection_changed(device, connected, pad_name, guid)
		local.log_info("Pad %d %s (director)" % [device, "connected" if connected else "disconnected"])
	yield(get_tree(), "idle_frame")
	yield(get_tree(), "idle_frame")  # a pad the filter blocks is blocked one frame later
	if local.joypads == null:
		return ["no gamepad filter", {}]
	return ["", local.joypads.status()]
