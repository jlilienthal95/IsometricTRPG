class_name ExpectedDamage
extends Consideration

func score_each(candidates: Array[ActionCandidate], context: AIContext) -> Array[ActionCandidate]:
	var candidate_damages: Dictionary = {}
	var max_damage = 0.0
	
	# create dictionary with candidates and estimated damage totals
	for candidate in candidates:
		var damage = calc_damage(candidate, context)
		if damage > max_damage:
			max_damage = damage
		candidate_damages[candidate] = damage
	
	# score each candidate, normalized from max_damage
	for candidate: ActionCandidate in candidate_damages:
		var consideration = get_consideration_name()
		var raw = normalize_score(candidate_damages[candidate], max_damage)
		candidate.scores[consideration] = raw
		candidate.scores[consideration + "_raw"] = candidate_damages[candidate]
		apply_weight(candidate, raw, context)
	
	# return scored candidates	
	return candidates
	
# determine rough expected damage from action and score candidate based on that.
# A line ability sums its expected damage over every opposing unit on the line.
func calc_damage(candidate: ActionCandidate, context: AIContext) -> float:
	var caster: Unit = context.acting_unit
	var ability: AbilityData = candidate.ability
	if AbilityLine.is_column_ability(ability):
		var net := ColumnEstimate.net_damage(context.grid, caster, candidate)
		candidate.expected_damage["normal_damage"] = maxf(0.0, net)
		candidate.expected_damage["crit_damage"] = 0.0
		return maxf(0.0, net)
	if ability == null or not ability.strikes_actors:
		return 0.0	# no strike, no damage (any harm comes from its effects)

	var targets: Array[BattleActor] = []
	if AbilityLine.is_line_ability(ability):
		# the line is cast from wherever the unit stands when it acts
		var origin: Vector3i = caster.grid_position if candidate.acts_first else candidate.end_cell()
		var direction := AbilityLine.direction_to(origin, candidate.target_cell)
		for cell in AbilityLine.cells(context.grid, origin, direction, ability):
			for actor in context.grid.get_actors_stacked_at(cell):
				if actor is Unit and actor != caster and actor.is_alive() and caster.data.is_hostile_to(actor.data):
					targets.append(actor)
	else:
		var target: BattleActor = context.grid.get_actor_at(candidate.target_cell)
		if target != null:
			targets.append(target)

	var normal_damage := 0.0
	var crit_damage := 0.0
	for target in targets:
		var split := _expected_against(caster, target, ability)
		normal_damage += split[0]
		crit_damage += split[1]

	candidate.expected_damage["normal_damage"] = normal_damage
	candidate.expected_damage["crit_damage"] = crit_damage

	# (damage if no crit * probability of no crit) + (damage if crit * probability of crit)
	return snappedf(normal_damage + crit_damage, 0.01)

# [normal share, crit share] of the expected damage of one hit on one target
func _expected_against(caster: Unit, target: BattleActor, ability: AbilityData) -> Array:
	var max_power: int = int(ability.base_power * caster.data.attack)
	var variance: int = int(max_power * Constants.POWER_VARIANCE)
	var max_crit_chance: float = Constants.BASE_CRIT_CHANCE + ability.base_crit_chance
	var expected_raw: int = int(max_power - (variance * 0.5))
	# same mitigation as a real hit (ActionResolver), so the AI's estimate can't drift
	var damage: float = ActionResolver.final_damage(
		expected_raw * ActionResolver.mitigation(caster.data.attack, target, ability.element),
		target, ability.element)
	return [damage * (1.0 - max_crit_chance), (damage * Constants.CRIT_MULTIPLIER) * max_crit_chance]

# considerations can opt out entirely (cheap gate before scoring)
func is_relevant(context: AIContext) -> bool:
	return true
	
func get_consideration_name() -> String:
	return "expected_damage"
