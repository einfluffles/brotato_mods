extends Node
# Keeps what the battle scene is made of loaded while in a lobby (host and clients): its sub-scenes,
# scripts, textures and sounds stay in the ResourceLoader cache, so each wave's change_scene()
# parses main.tscn alone instead of loading them all again. Not main.tscn itself: its inline
# sub-resources (the damage vignette's material) must be new each wave, as in the game. Released
# with the lobby, so a solo game afterwards loads the scene as the game does.

const BATTLE_SCENE := "res://main.tscn"

var held := []
var _in_lobby := false


func setup(transport: Node) -> void:
	transport.connect("lobby_ready", self, "_on_lobby_ready")
	transport.connect("lobby_left", self, "_on_lobby_left")


# Deferred: the session's handlers and the client's HELLO go first.
func _on_lobby_ready(_lobby_id: int, _is_host: bool) -> void:
	_in_lobby = true
	call_deferred("_take")


func _on_lobby_left() -> void:
	_in_lobby = false
	held = []


func _take() -> void:
	if not _in_lobby or not held.empty():
		return
	for path in ResourceLoader.get_dependencies(BATTLE_SCENE):
		var resource = load(path)
		if resource != null:
			held.append(resource)
