# gdlint: disable=max-public-methods
extends "res://mods-unpacked/einfluffles-TogetherLocal/scenario_steps.gd"
# The scenarios of local play, one coroutine each (scenario_<name>), run by scenario_runner.gd in
# every game of a session at once: in game windows by tools\play-local.ps1 -Scenario <name> (with a
# screenshot after every step), headless by tools/check-pair.sh (PAIR-TESTS lines). One
# definition for both. Each step is director commands (director.gd) on named games; read the
# runner's header for the rules (branches only on answers, never on a game's own clock).
#
# The host's runs use the game's own test settings (debug: invulnerable, short waves), so nobody
# dies and a wave takes 10 to 20 s. Docs: docs/testing.md ("Director and scenarios", "Pair tests").
#
# The shared steps (lobby_step, character_join_step, ...) are in scenario_steps.gd. A new
# scenario: a function scenario_<name>(r) here, its name in NAMES (and in HEADLESS when it
# needs no screenshots to say something), its launch settings in LAUNCH when it needs any, its
# row in docs/testing.md.

const Compat := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/compat.gd")
const NAMES := [
	"join", "join_wave_shop", "resume_leave_rejoin", "host_quits", "client_quits", "kick",
	"version_mismatch", "mod_mismatch", "bad_resync", "language", "three_players", "dlc_borrow",
	"version_mismatch_build", "damage_tiers", "dig_sites", "clients_hold_first", "fx_panels",
	"jungle_decor", "endless_rules", "endless_shop_change", "endless_resume"
]
# What tools/check-pair.sh runs by default: every scenario with checks (language, damage_tiers
# and jungle_decor have none) that needs no other mod (the endless_ ones load brotato:endless++:
# name them).
const HEADLESS := [
	"join", "join_wave_shop", "resume_leave_rejoin", "host_quits", "client_quits", "kick",
	"version_mismatch", "mod_mismatch", "bad_resync", "three_players", "dlc_borrow",
	"version_mismatch_build", "dig_sites", "clients_hold_first", "fx_panels"
]
# What a scenario needs from the launcher, one line each, read as text by tools\play-local.ps1
# and tools/check-pair.sh (keep the form "<name>": "key=value ..."): clients (how many), host_dlcs
# and client_dlcs (BT_LOCAL_DLCS: all, none or ids), no_join=1 (nobody hosts or joins by itself),
# client_ref or host_ref (that side runs brotato:together of a git ref; last_release: the newest
# tag brotato-together/* of another protocol than this worktree's, and without one the launchers
# skip the scenario), with (more mods of this worktree: mods/<folder>, comma-separated; play-local's
# -With). A launcher option given by hand wins over the scenario's setting.
const LAUNCH := {
	"three_players": "clients=2",
	"clients_hold_first": "clients=2",
	"dlc_borrow": "host_dlcs=all client_dlcs=none",
	"version_mismatch_build": "no_join=1 client_ref=last_release",
	"endless_rules": "clients=2 with=mods/brotato-endless",
	"endless_shop_change": "clients=2 with=mods/brotato-endless",
	"endless_resume": "with=mods/brotato-endless",
}
const LAUNCH_KEYS := [
	"clients", "host_dlcs", "client_dlcs", "no_join", "client_ref", "host_ref", "with"
]
const OTHER_VERSION := "0.0.0-pair"
const EXTRA_MOD := "einfluffles-PairExtra"  # a mod only the client has in mod_mismatch
const EXTRA_VERSION := "1.0.0"
const DIG_SITE_PX := 4.0  # dig_sites: how far a client's site may be from the host's
# brotato:endless++ (endless_ scenarios): its rules model, called through the director (call), not
# preloaded: the other scenarios run without the mod.
const ENDLESS_MOD := "einfluffles-BrotatoEndless"
const ENDLESS_SETTINGS := "res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
const ENDLESS_HOST := {
	"harvesting": true, "piggy_bank": false, "drops": true, "crates_and_percent_damage": false
}
const ENDLESS_OWN := {
	"harvesting": false, "piggy_bank": true, "drops": false, "crates_and_percent_damage": true
}
const ENDLESS_CHANGED := {
	"harvesting": false, "piggy_bank": false, "drops": true, "crates_and_percent_damage": true
}


# --- Scenarios ---


# The client joins through +connect_lobby: both in one lobby, the mod's HELLO / WELCOME done.
func scenario_join(r):
	yield(lobby_step(r, 12), "completed")
	yield(r.step("handshake"), "completed")
	var host = yield(r.state(H), "completed")
	var client = yield(r.state(C), "completed")
	r.check(
		host.lobby.members == 2 and host.lobby.is_host and host.session.ready == 1,
		"the host has the client in its lobby, handshake done (%s members, %s ready)" % [
			host.lobby.members, host.session.ready
		]
	)
	r.check(
		client.lobby.id == host.lobby.id and not client.lobby.is_host and client.session.ready == 1,
		"the client is in the host's lobby with the host's WELCOME (%s ready)" % client.session.ready
	)
	r.check(
		host.session.peer_ready >= 1 and client.session.peer_ready >= 1,
		"both sides saw peer_ready (host %s, client %s)" % [
			host.session.peer_ready, client.session.peer_ready
		]
	)
	r.check(
		host.session.error == "" and client.session.error == "",
		"no lobby error on either side ('%s', '%s')" % [host.session.error, client.session.error]
	)


# The host's Archaeologist dig sites (2 a wave from wave 2 on), one dug up per wave, and the
# Poacher's hunting area (1 a wave from wave 2 on), moved once per wave as a bonus kill in it
# moves it: the client shows the host's sites and areas where the host has them, in the same
# container, and none it rolled itself (both are random on every machine, and the game moved dig
# sites to main's own container in 1.2.0.5); and with each bonus kill the poacher mark at the kill
# and the area's flash, as the host does.
func scenario_dig_sites(r):
	var wave_sec := 10
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.on(H, {"cmd": "debug", "dig_sites": 2, "poacher_zones": 1}), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	for wave in [2, 3, 4]:
		yield(r.step("dig_sites%d" % wave), "completed")
		yield(r.on(H, {"cmd": "debug", "go": true}), "completed")
		yield(r.on("all", {"cmd": "wait_for", "scene": "main"}), "completed")
		for k in 3:
			yield(r.pause(2.0), "completed")
			if k == 1:
				yield(r.on(H, {"cmd": "debug", "dig": true, "poach": true}), "completed")
				yield(_poacher_marks_step(r, wave - 1), "completed")
				continue
			var host = yield(r.state(H), "completed")
			var client = yield(r.state(C), "completed")
			for key in ["dig_sites", "poacher_zones"]:
				var places: Array = host.get(key, [])
				r.check(
					not places.empty() and same_places(places, client.get(key, [])),
					"wave %d check %d: the client shows the host's %s (%s / %s)" % [
						wave, k, key, places, client.get(key)
					]
				)
		for _i in wave_sec + 60:
			var state = yield(r.state(H), "completed")
			if state.scene == "coop_shop":
				break
			if state.scene == "main" and state.get("upgrades", false):
				yield(r.on("all", {"cmd": "press", "key": "Enter"}), "completed")
			yield(r.pause(1.0), "completed")
		yield(r.on("all", {"cmd": "wait_for", "scene": "coop_shop"}), "completed")
		yield(r.pause(2.0), "completed")


# The poacher marks both games showed so far (the menu driver's poacher_marks: [x, y, areas
# flashing, container]), once the client caught up with the host: at least `count` (the debug
# poach kills; every kill in the area shows one, so the wave's own kills add theirs), each with
# the area flashing, the client's first ones where the host's were.
func _poacher_marks_step(r, count: int):
	var marks := []
	var shown := []
	for _i in 20:
		var host = yield(r.state(H), "completed")
		var client = yield(r.state(C), "completed")
		marks = host.get("poacher_marks", [])
		shown = client.get("poacher_marks", [])
		if marks.size() >= count and shown.size() >= marks.size():
			break
		yield(r.pause(0.25), "completed")
	var flashing := true
	for mark in marks:
		flashing = flashing and int(mark[2]) == 1
	r.check(
		(
			marks.size() >= count
			and flashing
			and shown.size() >= marks.size()
			and same_places(marks, shown.slice(0, marks.size() - 1))
		),
		"the client shows the poacher marks and the area's flash as the host does (%s / %s)" % [
			marks, shown
		]
	)


# In wave 1 the host draws three area telegraphs as Kozmik does (a Panel with an inline
# StyleBoxFlat, the director's debug panels): the client shows the same Panels (place, size,
# colours, container) through the FX mirror, and they take no mouse there.
func scenario_fx_panels(r):
	var wave_sec := 30
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.step("panels"), "completed")
	yield(r.on(H, {"cmd": "debug", "panels": 3}), "completed")
	yield(r.pause(2.0), "completed")
	var host = yield(r.state(H), "completed")
	var client = yield(r.state(C), "completed")
	var panels: Array = host.get("panels", [])
	var shown: Array = client.get("panels", [])
	r.check(panels.size() == 3, "the host has its three panels (%s)" % [panels])
	var same := shown.size() == panels.size()
	var ignored := true
	for panel in shown:
		same = same and panel in panels
		ignored = ignored and panel[5] == Control.MOUSE_FILTER_IGNORE
	r.check(same, "the client shows the host's panels (%s / %s)" % [panels, shown])
	r.check(ignored, "they take no mouse on the client")


# Whether client_sites (the menu driver's dig_sites or poacher_zones: [x, y, ..., container]) are
# host_sites: as many, each one at a different host site's position give or take DIG_SITE_PX
# (puppets take the host's position as the snapshot carries it) and alike in the rest (dug up or
# owner, container), so none of the client's own.
static func same_places(host_sites: Array, client_sites) -> bool:
	if typeof(client_sites) != TYPE_ARRAY or client_sites.size() != host_sites.size():
		return false
	var left := host_sites.duplicate()
	for site in client_sites:
		var found := -1
		for i in left.size():
			var host_at := Vector2(left[i][0], left[i][1])
			if host_at.distance_to(Vector2(site[0], site[1])) <= DIG_SITE_PX and _alike(left[i], site):
				found = i
				break
		if found < 0:
			return false
		left.remove(found)
	return true


# Everything after the position the same (an index read back from JSON may be a float).
static func _alike(host_site: Array, site: Array) -> bool:
	if host_site.size() != site.size():
		return false
	for k in range(2, site.size()):
		if typeof(site[k]) == TYPE_STRING or typeof(host_site[k]) == TYPE_STRING:
			if str(site[k]) != str(host_site[k]):
				return false
		elif float(site[k]) != float(host_site[k]):
			return false
	return true


func scenario_join_wave_shop(r):
	var wave_sec := 12
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.step("client_buys"), "completed")
	yield(clients_buy(r), "completed")


# Host and client play wave 1 into the shop; the host quits to the title screen and continues
# the saved run. The client takes saved player 1 on the co-op resume screen, leaves (the host
# gets saved player 1 back and does not load the shop), joins again, takes saved player 1
# again; the host takes saved player 2 and the shop loads with both.
func scenario_resume_leave_rejoin(r):
	var wave_sec := 10
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.step("host_quits_to_title"), "completed")
	yield(host_quits_run(r), "completed")
	var state = yield(r.state(H), "completed")
	r.check(
		state.run.saved and state.lobby.members == 2,
		"the host has a saved run and both are still in the lobby (%s, %s)" % [
			state.run.saved, state.lobby.members
		]
	)
	yield(r.step("host_continues"), "completed")
	yield(r.on(H, {"cmd": "button", "name": "ContinueButton"}), "completed")
	yield(r.on(BOTH, {"cmd": "wait_for", "scene": "coop_resume"}), "completed")
	yield(r.pause(1.5), "completed")
	var host = yield(r.state(H), "completed")
	var client = yield(r.state(C), "completed")
	r.check(
		host.run.count == 2 and host.resume_shown == 0 and host.players == 0,
		"the host's resume screen shows saved player 1 of 2, nobody in (%s, %s)" % [
			host.resume_shown, host.players
		]
	)
	r.check(
		client.resume_shown == 0 and client.resume_gold == host.resume_gold,
		"the client's copy shows the same saved player and gold (%s, %s)" % [
			client.resume_shown, client.resume_gold
		]
	)
	yield(r.step("client_takes_saved_player_1"), "completed")
	yield(_take_saved_player_1(r), "completed")
	yield(r.step("client_leaves"), "completed")
	yield(r.on(C, {"cmd": "leave"}), "completed")
	var back := {"cmd": "wait_for", "lobby.members": 1, "players": 0, "resume_shown": 0}
	yield(r.on(H, _with(back, {"timeout_sec": 10})), "completed")
	yield(r.pause(3.0), "completed")
	state = yield(r.state(H), "completed")
	r.check(
		state.scene == "coop_resume" and state.resume_shown == 0 and state.players == 0,
		"the host gives saved player 1 back and stays on the resume screen (%s, %s)" % [
			state.scene, state.resume_shown
		]
	)
	yield(r.step("client_rejoins"), "completed")
	yield(r.on(C, {"cmd": "join"}), "completed")
	yield(r.on(C, {"cmd": "wait_for", "scene": "coop_resume", "resume_shown": 0}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 2}), "completed")
	yield(r.pause(1.0), "completed")
	yield(r.step("client_takes_saved_player_1_again"), "completed")
	yield(_take_saved_player_1(r), "completed")
	yield(r.step("host_takes_saved_player_2"), "completed")
	yield(join_hold(r, H), "completed")
	yield(r.on(BOTH, {"cmd": "wait_for", "scene": "coop_shop"}), "completed")
	yield(r.pause(2.0), "completed")
	state = yield(r.state(H), "completed")
	r.check(
		state.players == 2 and state.run.count == 2,
		"the shop loads with both players (%s connected, %s in the run)" % [
			state.players, state.run.count
		]
	)


func _take_saved_player_1(r):
	yield(join_hold(r, C), "completed")
	var taken := {"cmd": "wait_for", "resume_shown": 1, "timeout_sec": 10}
	yield(r.on(H, _with(taken, {"players": 1})), "completed")
	yield(r.on(C, taken), "completed")


# The host's game closes mid-wave (its window's close): the client drops back to its own title
# screen with "The host left the lobby".
func scenario_host_quits(r):
	yield(lobby_step(r, 30), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.step("host_closes"), "completed")
	yield(r.pause(3.0), "completed")
	yield(r.on(H, {"cmd": "quit"}), "completed")  # the host's part ends here
	var out := {"cmd": "wait_for", "scene": "title_screen", "lobby.in": false}
	yield(r.on(C, out), "completed")
	var client = yield(r.state(C), "completed")
	var left: String = tr("BT_ERR_HOST_LEFT")
	r.check(
		client.session.error == left,
		"the client was told the host left ('%s')" % client.session.error
	)
	r.check(
		client.session.ready == 0 and not client.run.coop,
		"the client is on its own again (%s ready, co-op run %s)" % [
			client.session.ready, client.run.coop
		]
	)


# The client's game closes mid-wave (its window's close): the host plays on with the client's
# slot kept for a rejoin. tools/check-pair.sh also fails on a script error the closing game logs.
func scenario_client_quits(r):
	yield(lobby_step(r, 30), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.step("client_closes"), "completed")
	yield(r.pause(3.0), "completed")
	yield(r.on(C, {"cmd": "quit"}), "completed")  # the client's part ends here
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 1, "session.ready": 0}), "completed")
	yield(r.pause(2.0), "completed")
	var host = yield(r.state(H), "completed")
	r.check(
		host.scene == "main" and host.run.count == 2 and host.lobby.in,
		"the host plays on in its lobby with the client's slot kept (%s, %s in the run)" % [
			host.scene, host.run.count
		]
	)
	r.check(host.session.error == "", "the host shows no lobby error ('%s')" % host.session.error)


# The host kicks the client (Session.kick); the kicked client can join again.
func scenario_kick(r):
	yield(lobby_step(r, 12), "completed")
	yield(r.step("host_kicks"), "completed")
	yield(r.on(H, {"cmd": "kick"}), "completed")
	yield(r.on(C, {"cmd": "wait_for", "scene": "title_screen", "lobby.in": false}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 1, "session.ready": 0}), "completed")
	var client = yield(r.state(C), "completed")
	var kicked: String = tr("BT_ERR_KICKED")
	r.check(
		client.session.error == kicked,
		"the client was told it was removed ('%s')" % client.session.error
	)
	yield(r.step("client_joins_again"), "completed")
	yield(r.on(C, {"cmd": "join"}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 2, "session.ready": 1}), "completed")
	yield(r.on(C, {"cmd": "wait_for", "session.ready": 1}), "completed")


# A client with another brotato:together version is turned away with the code "mod" and both
# versions (Compat), shown in its language; with its own version again it joins.
func scenario_version_mismatch(r):
	yield(lobby_step(r, 12), "completed")
	yield(r.step("client_leaves"), "completed")
	yield(r.on(C, {"cmd": "leave"}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 1}), "completed")
	yield(r.step("client_with_another_version"), "completed")
	yield(r.on(C, {"cmd": "mod_version", "version": OTHER_VERSION}), "completed")
	yield(r.on(C, {"cmd": "join"}, true), "completed")  # in, then out again: may miss "in"
	yield(r.on(C, {"cmd": "wait_for", "lobby.in": false}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 1, "session.ready": 0}), "completed")
	var host = yield(r.state(H), "completed")
	var client = yield(r.state(C), "completed")
	var expected := rejected_text("mod", OTHER_VERSION, host.session.mod_version)
	r.check(
		client.session.error == expected,
		"the client was rejected with the code mod ('%s')" % client.session.error
	)
	r.check(
		client.session.ready == 0 and host.lobby.members == 1,
		"the client is not in the host's lobby (%s ready, the host has %s)" % [
			client.session.ready, host.lobby.members
		]
	)
	yield(r.step("client_with_its_version"), "completed")
	yield(r.on(C, {"cmd": "mod_version", "version": ""}), "completed")
	yield(r.on(C, {"cmd": "join"}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 2, "session.ready": 1}), "completed")
	yield(r.on(C, {"cmd": "wait_for", "session.ready": 1}), "completed")


# A client with a mod the host lacks is turned away with the code "mods": its text, in its own
# language (German here), names that mod; without the mod it joins.
func scenario_mod_mismatch(r):
	yield(lobby_step(r, 12), "completed")
	yield(r.step("client_leaves"), "completed")
	yield(r.on(C, {"cmd": "leave"}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 1}), "completed")
	yield(r.step("client_with_another_mod"), "completed")
	yield(r.on(C, {"cmd": "language", "locale": "de"}), "completed")
	yield(r.on(C, {"cmd": "mods", "mods": {EXTRA_MOD: EXTRA_VERSION}}), "completed")
	yield(r.on(C, {"cmd": "join"}, true), "completed")  # in, then out again: may miss "in"
	yield(r.on(C, {"cmd": "wait_for", "lobby.in": false}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 1, "session.ready": 0}), "completed")
	var host = yield(r.state(H), "completed")
	var client = yield(r.state(C), "completed")
	r.check(
		client.session.mods.get(EXTRA_MOD) == EXTRA_VERSION and not EXTRA_MOD in host.session.mods,
		"only the client has %s (client %s, host %s)" % [
			EXTRA_MOD, client.session.mods, host.session.mods
		]
	)
	var entry := "%s %s" % [EXTRA_MOD, EXTRA_VERSION]
	var reason = yield(
		r.on(C, {"cmd": "text", "key": "BT_REJECT_MODS", "args": [entry, "-"]}), "completed"
	)
	var shown = yield(
		r.on(C, {"cmd": "text", "key": "BT_ERR_REJECTED", "args": [reason[0].result.text]}),
		"completed"
	)
	var error: String = client.session.error
	r.check(
		str(shown[0].result.locale).begins_with("de") and error == shown[0].result.text,
		"the client was rejected with the code mods, in German ('%s')" % error
	)
	r.check(entry in error, "the client's text names %s" % entry)
	r.check(
		client.session.ready == 0 and host.lobby.members == 1,
		"the client is not in the host's lobby (%s ready, the host has %s)" % [
			client.session.ready, host.lobby.members
		]
	)
	yield(r.step("client_without_it"), "completed")
	yield(r.on(C, {"cmd": "mods", "mods": {}}), "completed")
	yield(r.on(C, {"cmd": "join"}), "completed")
	yield(r.on(H, {"cmd": "wait_for", "lobby.members": 2, "session.ready": 1}), "completed")
	yield(r.on(C, {"cmd": "wait_for", "session.ready": 1}), "completed")


# What a rejected client shows (session.gd, _handle_welcome).
static func rejected_text(code: String, mine: String, hosts: String) -> String:
	var reason: String = Compat.describe({"code": code, "args": [mine, hosts]})
	return Text.text("BT_ERR_REJECTED", [reason])


# Both games on the bad link profile; the host's next reliable send fails (LimitExceeded), the
# host runs a full resync for the client, and the run goes on: character selection, a wave.
func scenario_bad_resync(r):
	yield(lobby_step(r, 20), "completed")
	yield(r.step("bad_link"), "completed")
	yield(r.on(BOTH, {"cmd": "set_profile", "name": "bad"}), "completed")
	var before = yield(r.state(H), "completed")
	yield(r.on(H, {"cmd": "fail_send", "count": 1}), "completed")
	yield(character_join_step(r), "completed")
	var host = yield(r.state(H), "completed")
	r.check(
		host.session.peer_ready > before.session.peer_ready,
		"the host ran a full resync for the client (peer_ready %s -> %s)" % [
			before.session.peer_ready, host.session.peer_ready
		]
	)
	yield(select_until(r, "main"), "completed")
	yield(r.step("wave_on_a_bad_link"), "completed")
	yield(r.pause(4.0), "completed")
	host = yield(r.state(H), "completed")
	var client = yield(r.state(C), "completed")
	r.check(
		host.scene == "main" and client.scene == "main" and host.players == 2,
		"both play the wave after the resync (%s, %s, %s players)" % [
			host.scene, client.scene, host.players
		]
	)
	r.check(
		client.session.ready == 1 and host.session.ready == 1,
		"the session is still up on both sides"
	)


# Both games switch to German and Russian (the options' call) at the title screen with the
# lobby, in character selection and in the wave (the damage meter at each life bar). Screenshots
# only, no checks of the text.
func scenario_language(r):
	var wave_sec := 12
	yield(lobby_step(r, wave_sec), "completed")
	for locale in ["de", "ru"]:
		yield(r.step("lobby-" + locale), "completed")
		yield(r.on("all", {"cmd": "language", "locale": locale}), "completed")
		yield(r.pause(1.0), "completed")
		yield(character_join_step(r, "-" + locale), "completed")
		yield(select_until(r, "main", "-" + locale), "completed")
		yield(wave_to_shop(r, wave_sec, "-" + locale), "completed")
		yield(r.step("title-" + locale), "completed")
		yield(host_quits_run(r), "completed")


# Host and two or three clients (LAUNCH: clients=2; -Clients 3 in windows): all join, wave 1
# with its level-up, the shop, every client buys.
func scenario_three_players(r):
	var wave_sec := 12
	r.check(r.peers.size() >= 3, "a host and at least two clients (%s)" % [r.peers])
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	var host = yield(r.state(H), "completed")
	r.check(
		host.run.coop and host.run.count == r.peers.size(),
		"a co-op run with %d players (co-op %s, %s players)" % [
			r.peers.size(), host.run.coop, host.run.count
		]
	)
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.step("clients_buy"), "completed")
	yield(clients_buy(r), "completed")


# The host's player joins first (CoopService.bt_holds_wait). The clients hold accept before the
# host has joined: nobody joins, no hold progress shows (on the host nor on the clients), the
# clients' free slots say they wait for the host instead of the hold hint, and the host's screen
# asks its player to join first. Once the host's player is in, the clients see the hint again,
# their holds show progress and count: all three are in. LAUNCH: clients=2.
func scenario_clients_hold_first(r):
	var hold_ms := 3000
	var probe_ms := 1500  # into the hold: past the 0.7 s a join takes
	r.check(r.peers.size() >= 3, "a host and at least two clients (%s)" % [r.peers])
	yield(lobby_step(r, 12), "completed")
	yield(r.step("character_selection"), "completed")
	yield(r.on(H, {"cmd": "button", "name": "StartButton"}), "completed")
	yield(r.on("all", {"cmd": "wait_for", "scene": "character_selection"}), "completed")
	yield(r.pause(1.0), "completed")
	var texts = yield(r.on(r.peers, {
		H: {"cmd": "text", "key": "BT_HOST_JOIN_FIRST"},
		C: {"cmd": "text", "key": "BT_WAIT_HOST_JOIN"},
	}), "completed")
	var host_text: String = texts[0].result.text
	var wait_text: String = texts[1].result.text
	yield(r.step("clients_hold_first"), "completed")
	var commands := {H: {"cmd": "query", "after_ms": probe_ms}}
	for name in clients(r):
		commands[name] = _with(_hold(), {"hold_ms": hold_ms, "probe_ms": probe_ms})
	var answers = yield(r.on(r.peers, commands), "completed")
	var host: Dictionary = answers[0].state
	r.check(
		host.players == 0 and host.joining == 0 and host.join_texts == [host_text],
		"while the clients hold: nobody in, no hold progress, the host's screen says '%s' (%s, %s, %s)"
		% [host_text, host.players, host.joining, host.join_texts]
	)
	for i in range(1, r.peers.size()):
		var probe: Dictionary = answers[i].result.probe
		r.check(
			probe.joining == 0 and probe.join_hints == 0 and wait_text in probe.join_texts,
			"%s while holding: no hold progress, no hold hint, '%s' (%s, %s, %s)" % [
				r.peers[i], wait_text, probe.joining, probe.join_hints, probe.join_texts
			]
		)
	yield(r.pause(1.0), "completed")
	host = yield(r.state(H), "completed")
	r.check(host.players == 0, "the clients' holds before the host's did not join (%s)" % host.players)
	yield(r.step("host_joins"), "completed")
	yield(r.on(H, _hold()), "completed")
	yield(r.on(H, {"cmd": "wait_for", "players": 1, "timeout_sec": 10}), "completed")
	yield(r.pause(1.0), "completed")
	answers = yield(r.on("all", {"cmd": "query"}), "completed")
	for i in r.peers.size():
		var state: Dictionary = answers[i].state
		r.check(
			state.join_texts.empty() and state.join_hints > 0,
			"%s with the host's player in: the hold hint, no waiting text (%s, %s)" % [
				r.peers[i], state.join_hints, state.join_texts
			]
		)
	yield(r.step("clients_join"), "completed")
	var count := 1
	for name in clients(r):
		count += 1
		commands = {H: {"cmd": "query", "after_ms": 400}}
		commands[name] = _with(_hold(), {"probe_ms": 400})
		answers = yield(r.on([H, name], commands), "completed")
		r.check(
			answers[0].state.joining == 1 and answers[1].result.probe.joining == 1,
			"%s's hold shows its progress on the host and on its own screen (%s, %s)" % [
				name, answers[0].state.joining, answers[1].result.probe.joining
			]
		)
		yield(r.on(H, {"cmd": "wait_for", "players": count, "timeout_sec": 10}), "completed")
	host = yield(r.state(H), "completed")
	r.check(
		host.players == r.peers.size(),
		"held again after the host joined, all %d are in (%s)" % [r.peers.size(), host.players]
	)


# The host owns every DLC, the clients none (LAUNCH: host_dlcs=all client_dlcs=none). In the
# lobby at the title screen a client's game is its own (the borrowed DLC is parked); from
# character selection on it uses the host's DLC it lacks (session/dlc_borrow.gd) and its lobby
# details say so (the lobby page, opened from the pause menu in the shop). Back on the title
# screen the DLC is parked again, and after leaving the lobby it is gone.
func scenario_dlc_borrow(r):
	var wave_sec := 10
	var host = yield(r.state(H), "completed")
	var host_dlcs: Array = host.dlcs.owned
	r.check(not host_dlcs.empty(), "the host owns DLC (%s)" % [host_dlcs])
	var missing := {}
	var lacking := 0
	for name in clients(r):
		var client = yield(r.state(name), "completed")
		missing[name] = []
		for dlc_id in host_dlcs:
			if not dlc_id in client.dlcs.owned:
				missing[name].append(dlc_id)
		lacking += missing[name].size()
		r.say("  %s owns %s, lacks %s" % [name, client.dlcs.owned, missing[name]])
	r.check(lacking > 0, "a client lacks a DLC the host owns")
	yield(lobby_step(r, wave_sec), "completed")
	yield(clients_own_only(r, "at the title screen in the lobby (parked)"), "completed")
	yield(character_join_step(r), "completed")
	yield(r.step("borrowed"), "completed")
	yield(clients_borrow(r, missing), "completed")
	yield(select_until(r, "main"), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.step("client_lobby_page"), "completed")
	yield(r.on(C, {"cmd": "press", "key": "Escape"}), "completed")
	yield(r.pause(1.0), "completed")
	yield(r.on(C, {"cmd": "button", "name": "BrotatoTogetherLobbyButton"}), "completed")
	yield(r.pause(1.5), "completed")
	yield(clients_borrow(r, missing), "completed")
	yield(r.step("back_to_title"), "completed")
	yield(r.on(C, {"cmd": "press", "key": "Escape", "times": 2}), "completed")
	yield(host_quits_run(r), "completed")
	yield(r.pause(1.0), "completed")
	yield(clients_own_only(r, "back at the title screen in the lobby (parked)"), "completed")
	yield(r.step("clients_leave"), "completed")
	yield(r.on(clients(r), {"cmd": "leave"}), "completed")
	yield(r.pause(1.0), "completed")
	yield(clients_own_only(r, "after leaving the lobby"), "completed")


# Every client's game has the DLC it owns, no borrowed one.
func clients_own_only(r, when: String):
	for name in clients(r):
		var state = yield(state_when_size(r, name, "dlcs.borrowed", 0, 10), "completed")
		r.check(
			state.dlcs.borrowed.empty() and state.dlcs.available.size() == state.dlcs.owned.size(),
			"%s has only its own DLC %s (available %s)" % [name, when, state.dlcs.available]
		)


# Every client uses the host's DLC it lacks (`missing`: client -> ids), and its lobby details
# say so (BT_DLC_BORROWED; every game is in English here).
func clients_borrow(r, missing: Dictionary):
	var note: String = Text.text("BT_DLC_BORROWED", [""]).strip_edges()
	for name in clients(r):
		var want: Array = missing[name]
		var state = yield(state_when_size(r, name, "dlcs.borrowed", want.size()), "completed")
		var borrowed: Array = state.dlcs.borrowed
		var all_in := borrowed.size() == want.size()
		for dlc_id in want:
			all_in = all_in and dlc_id in borrowed
		r.check(all_in, "%s uses the host's DLC it lacks (%s)" % [name, borrowed])
		if want.empty():
			continue
		var lines := []
		for line in str(state.lobby.details).split("\n"):
			if note in line:
				lines.append(line)
		r.check(lines.size() == 1, "%s's lobby details: '%s'" % [name, "; ".join(lines)])


# One side runs another build of brotato:together (LAUNCH: client_ref=last_release, the newest
# tag brotato-together/* of another protocol; -ClientRef or -HostRef name another). Nobody joins by
# itself: the host opens its lobby, the clients switch to German and accept an invite. The lobby's
# mod tag (brotato:together and its protocol) turns each client away: it shows why in its own
# build's words, naming both tags; a client of this worktree in German (BT_ERR_LOBBY_VERSION). The
# host keeps its lobby, alone, without an error. (version_mismatch: one protocol, another mod
# version, rejected on HELLO.)
func scenario_version_mismatch_build(r):
	var refs := {}
	var other := false
	for name in r.peers:
		var state = yield(r.state(name), "completed")
		refs[name] = str(state.get("ref", ""))
		other = other or refs[name] != refs[H]
	r.check(other, "host and clients run different builds (%s)" % [refs])
	yield(r.step("lobby"), "completed")
	yield(r.on(H, {"cmd": "host_lobby"}), "completed")
	yield(r.on(clients(r), {"cmd": "language", "locale": "de"}), "completed")
	yield(r.pause(1.0), "completed")
	var host = yield(r.state(H), "completed")
	var host_tag: String = host.lobby.tag
	yield(r.step("clients_refused"), "completed")
	yield(r.on(clients(r), {"cmd": "join", "wait": false}), "completed")
	for name in clients(r):
		var state = null
		for i in 20:
			if i > 0:
				yield(r.pause(1.0), "completed")
			state = yield(r.state(name), "completed")
			if state.session.error != "":
				break
		var error: String = state.session.error
		var tag: String = state.lobby.tag
		r.say("  %s (%s): '%s'" % [name, refs[name] if refs[name] != "" else "this worktree", error])
		r.check(not state.lobby.in and error != "", "%s is not in the lobby and shows why" % name)
		r.check(
			host_tag != tag and host_tag in error and tag in error,
			"%s's reason names both builds (host %s, own %s)" % [name, host_tag, tag]
		)
		if refs[name] == "":  # this worktree's build: the German text
			var command := {"cmd": "text", "key": "BT_ERR_LOBBY_VERSION", "args": [host_tag, tag]}
			var text = yield(r.on(name, command), "completed")
			r.check(
				str(text[0].result.locale).begins_with("de") and error == text[0].result.text,
				"%s's reason is its German text ('%s')" % [name, text[0].result.text]
			)
	yield(r.pause(2.0), "completed")  # the main menu's error line, for the screenshot
	yield(r.step("host_unharmed"), "completed")
	yield(r.pause(3.0), "completed")
	host = yield(r.state(H), "completed")
	r.check(
		host.lobby.in and host.lobby.is_host and host.lobby.members == 1 and host.session.error == "",
		"the host keeps its lobby, alone, no error (%s, %s members, '%s')" % [
			host.lobby.in, host.lobby.members, host.session.error
		]
	)
	r.check(host.scene == "title_screen", "the host is on the title screen (%s)" % host.scene)

# Host and client in wave 1, each given a weapon of tier II, III and IV (the debug command's
# weapons): the damage meter's sources at both life bars show their tier's outline, on both
# screens. Screenshots only, no checks.
func scenario_damage_tiers(r):
	var wave_sec := 40
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.step("weapons"), "completed")
	var weapons := ["weapon_smg_2", "weapon_minigun_3", "weapon_thunder_sword_4"]
	yield(r.on(H, {"cmd": "debug", "weapons": weapons}), "completed")
	yield(r.pause(10.0), "completed")
	yield(r.step("hud"), "completed")
	yield(r.pause(1.0), "completed")


# Windows only (screenshots): wave 2 on the jungle's background (the director's debug with
# background), with its ferns, trees and rocks. The client shows the decor where the host has it,
# and the ferns the enemies walk through lie flat as on the host, not over the dropped fruit.
func scenario_jungle_decor(r):
	var wave_sec := 25
	yield(lobby_step(r, wave_sec), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.on(H, {"cmd": "debug", "background": "bg_jungle_1"}), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.on(H, {"cmd": "debug", "go": true}), "completed")
	yield(r.on("all", {"cmd": "wait_for", "scene": "main"}), "completed")
	yield(r.pause(2.0), "completed")
	yield(r.step("jungle_start"), "completed")
	yield(r.pause(12.0), "completed")
	yield(r.step("jungle_trampled"), "completed")
	yield(r.pause(1.0), "completed")


# --- With brotato:endless++ (LAUNCH: with=mods/brotato-endless) ---


# The host's player 1 picks the rules (ENDLESS_HOST, remembered on its machine), client1 remembers
# other ones, client2 has them as its Mod Loader config. Every game's run has the host's rules, in
# the wave and in the shop; nobody can change them there, a client's set_rules is refused; the
# clients' run states come on RunApply's fast path. LAUNCH: clients=2.
func scenario_endless_rules(r):
	var wave_sec := 12
	r.check(r.peers.size() >= 3, "a host and at least two clients (%s)" % [r.peers])
	yield(lobby_step(r, wave_sec), "completed")
	yield(_endless_choices_step(r), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.step("endless_wave"), "completed")
	yield(_endless_rules_step(r, ENDLESS_HOST, "in wave 1"), "completed")
	yield(_endless_locked_step(r, "in wave 1"), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.step("endless_shop"), "completed")
	yield(_endless_rules_step(r, ENDLESS_HOST, "in the shop"), "completed")
	yield(_endless_locked_step(r, "in the shop after wave 1"), "completed")
	yield(_endless_store_step(r), "completed")


# The wave-20 shop (the director's debug wave 19 in wave 1): only the host's player 1 can change
# the rules; its change reaches every client although the run's fingerprint does not see it. In
# wave 20 they are fixed. LAUNCH: clients=2.
func scenario_endless_shop_change(r):
	var wave_sec := 10
	r.check(r.peers.size() >= 3, "a host and at least two clients (%s)" % [r.peers])
	yield(lobby_step(r, wave_sec), "completed")
	yield(_endless_choices_step(r), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(r.step("endless_wave_19"), "completed")
	yield(r.on(H, {"cmd": "debug", "wave": 19}), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(r.step("endless_wave_20_shop"), "completed")
	var shop = yield(_endless_call(r, "all", "is_wave_20_shop"), "completed")
	var can = yield(_endless_call(r, "all", "can_change"), "completed")
	for i in r.peers.size():
		r.check(shop[i].result.value, "%s is in the wave-20 shop" % r.peers[i])
		r.check(
			can[i].result.value == (r.peers[i] == H),
			"%s: %s" % [
				r.peers[i],
				"player 1 can change the rules" if r.peers[i] == H else "cannot change them"
			]
		)
	var refused = yield(_endless_call(r, clients(r), "set_rules", [ENDLESS_OWN]), "completed")
	for i in refused.size():
		r.check(not refused[i].result.value, "%s's set_rules is refused" % clients(r)[i])
	yield(_endless_rules_step(r, ENDLESS_HOST, "before the change"), "completed")
	yield(r.step("endless_host_changes"), "completed")
	var changed = yield(_endless_call(r, H, "set_rules", [ENDLESS_CHANGED]), "completed")
	r.check(changed[0].result.value, "the host's player 1 changes the rules")
	yield(_endless_rules_step(r, ENDLESS_CHANGED, "after the change"), "completed")
	var chosen = yield(_endless_call(r, H, "chosen"), "completed")
	r.check(
		same_rules(chosen[0].result.value, ENDLESS_CHANGED),
		"the host's machine remembers the change (%s)" % [chosen[0].result.value]
	)
	yield(r.step("endless_wave_20"), "completed")
	yield(r.on(H, {"cmd": "debug", "go": true}), "completed")
	yield(r.on("all", {"cmd": "wait_for", "scene": "main"}), "completed")
	yield(r.pause(2.0), "completed")
	yield(_endless_rules_step(r, ENDLESS_CHANGED, "in wave 20"), "completed")
	yield(_endless_locked_step(r, "in wave 20"), "completed")
	yield(_endless_store_step(r), "completed")


# Wave 1 into the shop with the host's rules; the host quits to the title screen, its machine now
# remembers other rules, and it continues the saved run with the client (as resume_leave_rejoin):
# every game's run has the saved rules again.
func scenario_endless_resume(r):
	var wave_sec := 10
	yield(lobby_step(r, wave_sec), "completed")
	yield(_endless_choices_step(r), "completed")
	yield(character_join_step(r), "completed")
	yield(select_until(r, "main"), "completed")
	yield(wave_to_shop(r, wave_sec), "completed")
	yield(_endless_rules_step(r, ENDLESS_HOST, "before the host quits"), "completed")
	yield(r.step("host_quits_to_title"), "completed")
	yield(host_quits_run(r), "completed")
	var remembered = yield(_endless_call(r, H, "remember", [ENDLESS_CHANGED]), "completed")
	r.check(remembered[0].result.value, "the host's machine now remembers other rules")
	yield(r.step("host_continues"), "completed")
	yield(r.on(H, {"cmd": "button", "name": "ContinueButton"}), "completed")
	yield(r.on(BOTH, {"cmd": "wait_for", "scene": "coop_resume"}), "completed")
	yield(r.pause(1.5), "completed")
	yield(take_saved_player_1(r), "completed")
	yield(join_hold(r, H), "completed")
	yield(r.on(BOTH, {"cmd": "wait_for", "scene": "coop_shop"}), "completed")
	yield(r.pause(2.0), "completed")
	yield(r.step("endless_resumed"), "completed")
	yield(_endless_rules_step(r, ENDLESS_HOST, "in the resumed run"), "completed")
	yield(_endless_locked_step(r, "in the resumed shop"), "completed")
	yield(_endless_store_step(r), "completed")


# brotato:endless++ in every game; this machine's choice: the host's player 1 picks ENDLESS_HOST
# (remembered), client1 remembers ENDLESS_OWN, client2 and on have it as their Mod Loader config.
func _endless_choices_step(r):
	yield(r.step("endless_choices"), "completed")
	var answers = yield(r.on("all", {"cmd": "query"}), "completed")
	for i in r.peers.size():
		r.check(
			ENDLESS_MOD in answers[i].state.session.mods,
			"%s has brotato:endless++ (%s)" % [r.peers[i], answers[i].state.session.mods]
		)
	var commands := {H: _endless_command("remember", [ENDLESS_HOST])}
	for name in clients(r):
		commands[name] = _endless_command("remember", [ENDLESS_OWN])
		if name != C:
			commands[name] = {"cmd": "mod_config", "mod": ENDLESS_MOD, "data": ENDLESS_OWN}
	yield(r.on(r.peers, commands), "completed")
	var chosen = yield(_endless_call(r, "all", "chosen"), "completed")
	for i in r.peers.size():
		var want: Dictionary = ENDLESS_HOST if r.peers[i] == H else ENDLESS_OWN
		r.check(
			same_rules(chosen[i].result.value, want),
			"%s's own choice is %s (%s)" % [r.peers[i], want, chosen[i].result.value]
		)


# Every game's run has `rules` (a client's once the host's run state is in), looked at up to
# `tries` times a second apart.
func _endless_rules_step(r, rules: Dictionary, when: String, tries := 10):
	var answers := []
	for i in tries:
		if i > 0:
			yield(r.pause(1.0), "completed")
		answers = yield(_endless_call(r, "all", "run_rules"), "completed")
		var all_same := true
		for answer in answers:
			all_same = all_same and same_rules(answer.result.value, rules)
		if all_same:
			break
	for i in r.peers.size():
		r.check(
			same_rules(answers[i].result.value, rules),
			"%s %s: the run's rules are %s (%s)" % [r.peers[i], when, rules, answers[i].result.value]
		)


# Nobody can change the rules now, and a client's set_rules (its own choice) changes nothing.
func _endless_locked_step(r, when: String):
	var can = yield(_endless_call(r, "all", "can_change"), "completed")
	for i in r.peers.size():
		r.check(not can[i].result.value, "%s cannot change the rules %s" % [r.peers[i], when])
	var before = yield(_endless_call(r, "all", "run_rules"), "completed")
	var refused = yield(_endless_call(r, clients(r), "set_rules", [ENDLESS_OWN]), "completed")
	var after = yield(_endless_call(r, "all", "run_rules"), "completed")
	for i in refused.size():
		r.check(not refused[i].result.value, "%s's set_rules is refused" % clients(r)[i])
	for i in r.peers.size():
		r.check(
			same_rules(after[i].result.value, before[i].result.value),
			"%s's rules stay as they were (%s)" % [r.peers[i], after[i].result.value]
		)


# Every client built its run states on RunApply's fast path, none unlike a whole deserialize, and
# none the full way for brotato:endless++: a fallback only for a gear part that came whole
# (RunStore's expected one, as without the mod), no player deserialized for a mod's extension.
func _endless_store_step(r):
	var answers = yield(r.on(clients(r), {"cmd": "query"}), "completed")
	for i in answers.size():
		var store: Dictionary = answers[i].state.get("store", {})
		var why := str(store.get("last_fallback", ""))
		r.check(
			(
				float(store.get("partial", 0)) > 0
				and store.get("mismatches") == 0.0
				and (why == "" or why.begins_with("part g") and why.ends_with("came whole"))
				and not "extends" in str(store.get("last_rebuilt", ""))
			),
			"%s's run states on the fast path (%s)" % [clients(r)[i], store]
		)


# brotato:endless++'s rules model (ENDLESS_SETTINGS) on `actors`. Yields; the answers.
func _endless_call(r, actors, method: String, args := []):
	var answers = yield(r.on(actors, _endless_command(method, args)), "completed")
	return answers


static func _endless_command(method: String, args := []) -> Dictionary:
	return {"cmd": "call", "script": ENDLESS_SETTINGS, "method": method, "args": args}


# Rules by id (from JSON), the same switches as `want`.
static func same_rules(rules, want: Dictionary) -> bool:
	if typeof(rules) != TYPE_DICTIONARY or rules.size() != want.size():
		return false
	for id in want:
		if rules.get(id) != want[id]:
			return false
	return true
