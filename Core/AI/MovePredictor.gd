class_name MovePredictor
extends RefCounted

# Where a walk really ends: ice or wind crossed on the way takes the walker
# over. Reads the board with the same push rules the game uses and moves
# nothing. Magnetics doesn't move anyone yet; a force of its own goes in here.

# { "cell": where the walker ends up, "damage": { actor: amount } } for walking
# `path` (the cells in order) from `origin`
static func predict(grid: BattleGrid, actor: BattleActor, origin: Vector3i, path: Array[Vector3i]) -> Dictionary:
	var previous := origin
	for cell in path:
		var push := _push_on(grid, actor, cell, Direction.between(previous, cell))
		if not push.is_empty():
			return _follow(grid, actor, cell, push)
		previous = cell
	return { "cell": previous, "damage": {} }

# { "force", "direction" } that takes over on entering `cell`, or {} for none
static func _push_on(grid: BattleGrid, actor: BattleActor, cell: Vector3i, heading: Direction.Cardinal) -> Dictionary:
	var push := {}
	var tile: BattleTileData = grid.get_tile(cell)
	if tile == null:
		return push
	# in the tile's own order: the last force to redirect the walker wins
	for instance in tile.active_effects:
		if instance.effect_id == EffectId.Id.SLIPPERY and heading != Direction.NONE:
			push = { "force": EffectRegistry.get_handler(EffectId.Id.SLIPPERY).force(), "direction": heading }
		elif instance.effect_id == EffectId.Id.WINDY and instance.direction != Direction.NONE \
				and WindyHandler.can_carry(actor):
			push = { "force": EffectRegistry.get_handler(EffectId.Id.WINDY).force(), "direction": instance.direction }
	return push

static func _follow(grid: BattleGrid, actor: BattleActor, from: Vector3i, push: Dictionary) -> Dictionary:
	var force: ForcedMovement = push["force"]
	var result := force.predict(grid, actor, from, push["direction"], 999)
	# a slide that crosses wind is taken over by it (wind suppresses ice, so
	# never the other way round)
	if not force.suppressed_effects.has(EffectId.Id.WINDY):
		for cell: Vector3i in result["path"]:
			var tile: BattleTileData = grid.get_tile(cell)
			var wind := tile.get_effect(EffectId.Id.WINDY)
			if wind != null and wind.direction != Direction.NONE and WindyHandler.can_carry(actor):
				return _follow(grid, actor, cell, { "force": EffectRegistry.get_handler(EffectId.Id.WINDY).force(), "direction": wind.direction })
	return { "cell": result["cell"], "damage": result["damage"] }
