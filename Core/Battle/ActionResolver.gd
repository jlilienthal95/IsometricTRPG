class_name ActionResolver
extends Node

# Resolves an ability from caster against a target (Unit or BattleObject).
# Pure calculation — no animation, no HP mutation. Callers apply the result.
func resolve(caster: Unit, target, ability: AbilityData) -> ActionResult:
	DebugLog.ability("resolving ability: %s" % ability.ability_name)
	# early return if ability misses
	var hit_roll = randf()
	if hit_roll > ability.base_hit_chance:
		return ActionResult.create(0, true)

	var damage_result = _calc_damage(caster, target, ability)
	return ActionResult.create(damage_result[0], false, damage_result[1], ability.element)

func _calc_damage(caster: Unit, target, ability: AbilityData) -> Array:
	# NOTE: named max_power, not "max" — shadowing the built-in max() with a
	# local variable makes the later maxi() call a runtime crash in GDScript
	var max_power: int = int(ability.base_power * caster.data.attack)
	var variance: int = int(max_power * Constants.POWER_VARIANCE)
	var raw: float = randi_range(max_power - variance, max_power)
	var is_critical: bool = false

	if randf() < (Constants.BASE_CRIT_CHANCE + ability.base_crit_chance):
		raw *= Constants.CRIT_MULTIPLIER
		is_critical = true

	return [final_damage(raw * mitigation(caster.data.attack, target, ability.element), target, ability.element), is_critical]

# =============================================================================
# SHARED DAMAGE MATH (also used by the AI's ExpectedDamage estimate)
# =============================================================================

# fraction of the raw hit that gets through: attack / (attack + defense).
# Defense is weighed against the attacker, never subtracted flat, so equal
# attack and defense halve the hit (flat subtraction zeroed it), a target with
# no defense takes it all, and a much stronger defender shrinks it a lot
# without ever reaching zero. Elemental affinity multiplies on top
# (0 = total resistance, 2 = double damage).
static func mitigation(attack: float, target, element) -> float:
	var defense: float = maxf(0.0, target.data.defense) * Constants.DEFENSE_WEIGHT
	var ratio: float = 1.0 if attack + defense <= 0.0 else attack / (attack + defense)
	return ratio * affinity(target, element)

static func affinity(target, element) -> float:
	return target.data.elemental_affinities.get(element, 1.0)

# rounds a mitigated hit to whole damage. A landed hit always deals at least 1,
# unless the target is fully resistant to the element (affinity 0).
static func final_damage(amount: float, target, element) -> int:
	if affinity(target, element) <= 0.0:
		return 0
	return maxi(1, roundi(amount))
