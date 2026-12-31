class_name TravelRisk
extends Consideration

# What getting there costs: crash damage from wind or ice on the way, as a
# share of each body's remaining HP. Hurting itself or an ally counts against
# the move, hurting an enemy counts for it.

const LETHAL_PENALTY := -5.0	# a move that would kill the walker

func score(candidate: ActionCandidate, context: AIContext) -> float:
	var actor: Unit = context.acting_unit
	var total := 0.0
	for hurt in candidate.travel_damage:
		if not hurt is Unit:
			continue
		var amount: int = candidate.travel_damage[hurt]
		if hurt == actor and amount >= actor.data.current_hp:
			return LETHAL_PENALTY
		var share := minf(float(amount) / maxi(hurt.data.current_hp, 1), 1.0)
		if hurt == actor or actor.data.is_ally_of(hurt.data):
			total -= share
		elif actor.data.is_hostile_to(hurt.data):
			total += share
	return total

func get_consideration_name() -> String:
	return "travel_risk"
