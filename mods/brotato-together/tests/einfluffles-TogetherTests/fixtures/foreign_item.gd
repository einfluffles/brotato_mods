extends ItemData
# Fixture (run_fixture.gd): another mod's item whose resource adds a field to what it serializes.

var charge := 0


func serialize() -> Dictionary:
	var serialized: Dictionary = .serialize()
	serialized["charge"] = charge
	return serialized


func deserialize_and_merge(serialized: Dictionary) -> void:
	.deserialize_and_merge(serialized)
	charge = int(serialized.get("charge", 0))
