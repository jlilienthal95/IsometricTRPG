class_name ColumnEstimate
extends RefCounted

# A deliberately rough guess at what a column wind cast would do. It does not
# simulate movement, so the AI knows no more than a player glancing at the map:
# every unit the wind can lift crashes once, and takes a second hit when another
# liftable unit is upwind of it (and likely to slam into it). Walls partway,
# immune bodies and longer chains are ignored.

# damage to opponents minus damage to the caster's own side
static func net_damage(grid: BattleGrid, caster: Unit, candidate: ActionCandidate) -> float:
	var ability: AbilityData = candidate.ability
	if not ability.effects.has(EffectId.Id.WINDY):
		return 0.0
	# where the caster will be standing when it casts
	var caster_cell: Vector3i = caster.grid_position if candidate.acts_first else candidate.end_cell()
	var total := 0.0
	var upwind := false	# a liftable unit has already been passed
	for cell in AbilityLine.column(grid, candidate.target_cell, candidate.direction):
		var actors: Array = grid.get_actors_stacked_at(cell).filter(func(a): return a != caster)
		if cell == caster_cell:
			actors.append(caster)
		for actor in actors:
			if not actor is Unit or not actor.is_alive() or actor.data.immunities.has(EffectId.Id.FEATHER):
				continue
			var damage := EffectDamageResolver.portion(actor, WindyHandler.CRASH_MULTIPLIER) * (2 if upwind else 1)
			upwind = true
			if actor == caster or caster.data.is_ally_of(actor.data):
				total -= damage
			elif caster.data.is_hostile_to(actor.data):
				total += damage
	return total
