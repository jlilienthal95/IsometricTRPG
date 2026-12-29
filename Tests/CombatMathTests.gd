class_name CombatMathTests
extends TestSuite

# ActionResolver damage math: defense is weighed against attack as a ratio,
# never subtracted flat, and a landed hit always deals at least 1 unless the
# target fully resists the element.

class FakeTarget:
	var data := BattleActorData.new()
	func _init(defense: int, affinities: Dictionary = {}) -> void:
		data.defense = defense
		for element in affinities:
			data.elemental_affinities[element] = affinities[element]

func _init() -> void:
	suite_name = "CombatMath"

func run() -> void:
	_test_mitigation_ratio()
	_test_minimum_damage()
	await _test_equal_stats_never_zero()

func _test_mitigation_ratio() -> void:
	var el = ElementData.Element.values()[0]
	check_eq(ActionResolver.mitigation(26.0, FakeTarget.new(0), el), 1.0, "mitigation: no defense takes the full hit")
	check_eq(ActionResolver.mitigation(26.0, FakeTarget.new(26), el), 0.5, "mitigation: equal attack and defense halve the hit")
	check(ActionResolver.mitigation(3.0, FakeTarget.new(26), el) > 0.0, "mitigation: a far stronger defender never reduces it to zero")
	check_eq(ActionResolver.mitigation(26.0, FakeTarget.new(26, {el: 2.0}), el), 1.0, "mitigation: element weakness multiplies on top")

func _test_minimum_damage() -> void:
	var el = ElementData.Element.values()[0]
	check_eq(ActionResolver.final_damage(0.2, FakeTarget.new(50), el), 1, "minimum: a landed hit always deals at least 1")
	check_eq(ActionResolver.final_damage(30.0, FakeTarget.new(0, {el: 0.0}), el), 0, "minimum: total elemental resistance deals 0")
	check_eq(ActionResolver.final_damage(12.6, FakeTarget.new(0), el), 13, "rounding: damage rounds to nearest")

# the reported bug: Theo (attack 26) vs Auburn (defense 26) used to deal 0
func _test_equal_stats_never_zero() -> void:
	var data = TestSuite.make_unit_data(null)
	data.resolve()
	data.attack = 26
	var caster = TestSuite.new_unit(data)
	var resolver = ActionResolver.new()
	var ability = AbilityData.new()
	ability.base_power = 1.0
	ability.base_crit_chance = -1.0	# no crits: test the normal range
	var target = FakeTarget.new(26)
	var lo := 9999
	var hi := 0
	for i in 200:
		var dmg: int = resolver._calc_damage(caster, target, ability)[0]
		lo = mini(lo, dmg)
		hi = maxi(hi, dmg)
	# raw 21..26 (26 - 20% variance) halved -> 10..13
	check(lo >= 10 and hi <= 13, "equal stats: 26 atk vs 26 def lands 10..13, never 0", "got %d..%d" % [lo, hi])
	caster.free()
	resolver.free()
