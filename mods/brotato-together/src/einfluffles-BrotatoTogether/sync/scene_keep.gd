extends Node
# Keeps the battle scene loaded while in a lobby (host and clients). Its PackedScene holds every
# sub-scene, texture, script and sound it needs, so they stay in the ResourceLoader cache and each
# wave's change_scene() instances them instead of loading them again. Released with the lobby, so
# a solo game afterwards loads the scene as the game does.

const BATTLE_SCENE := "res://main.tscn"

var held: PackedScene = null


func setup(transport: Node) -> void:
	transport.connect("lobby_ready", self, "_on_lobby_ready")
	transport.connect("lobby_left", self, "_on_lobby_left")


func _on_lobby_ready(_lobby_id: int, _is_host: bool) -> void:
	if held == null:
		held = load(BATTLE_SCENE) as PackedScene


func _on_lobby_left() -> void:
	held = null
