class_name EffectDamageResolver
extends RefCounted

const VARIANCE_PERCENT: float = 0.2

# the share of an actor's max HP that `multiplier` stands for, at least 1.
# Also used on its own for crashes and healing (no variance, no modifiers).
static func portion(actor, multiplier: float) -> int:
	return maxi(1, roundi(actor.data.max_hp * Constants.ENVIRONMENT_HP_FRACTION * multiplier))

# one tick of effect damage: the portion with downward variance, then elemental
# resistance and the weakness bonus
static func resolve(target, effect_id: EffectId.Id, multiplier: float, element: ElementData.Element = ElementData.Element.NONE) -> int:
	var affinity: float = ActionResolver.affinity(target, element)
	if affinity <= 0.0:
		return 0
	var base := portion(target, multiplier)
	var amount := float(randi_range(base - int(base * VARIANCE_PERCENT), base)) * affinity
	if target.data.weaknesses.has(effect_id):
		amount *= 1.5	# the only place weakness applies; tune during playtesting
	# immunity is checked before this is ever called
	return maxi(1, roundi(amount))
