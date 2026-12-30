class_name AbilityDataTests
extends TestSuite

# AbilityData's inspector hides settings that can't matter for the ability as
# set up (AbilityData.applies). These pin the rules, and check every rule
# names a real property, so a rename can't silently break the hiding.

func _init() -> void:
	suite_name = "AbilityData"

func run() -> void:
	_test_rules_name_real_properties()
	_test_strike()
	_test_line()
	_test_elevation_and_animation()
	_test_real_abilities_load()

const RULED := [&"base_hit_chance", &"base_crit_chance", &"base_power", &"element", &"area_of_effect",
	&"max_elevation_difference", &"animation_path", &"charge_frame", &"impact_on_arrival",
	&"animation_fps", &"impact_frame"]

# what the inspector would show: the property list after _validate_property
func _shown(ability: AbilityData) -> Dictionary:
	var shown := {}
	for p in ability.get_property_list():
		if p.usage & PROPERTY_USAGE_EDITOR:
			shown[StringName(p.name)] = true
	return shown

func _test_rules_name_real_properties() -> void:
	var names := {}
	for p in AbilityData.new().get_property_list():
		names[StringName(p.name)] = true
	for prop in RULED:
		check(names.has(prop), "rules: %s is a real property" % prop)

func _test_strike() -> void:
	var a := AbilityData.new()
	var shown := _shown(a)
	for prop in [&"base_hit_chance", &"base_crit_chance", &"base_power", &"element"]:
		check(shown.has(prop), "strike on: %s shown" % prop)
	a.strikes_actors = false
	shown = _shown(a)
	for prop in [&"base_hit_chance", &"base_crit_chance", &"base_power", &"element"]:
		check(not shown.has(prop), "strike off: %s hidden" % prop)
	check(shown.has(&"effects") and shown.has(&"ability_force"), "strike off: effects and force still shown")

func _test_line() -> void:
	var a := AbilityData.new()
	a.animation_id = "gust"
	check(_shown(a).has(&"animation_path"), "not a line: animation path shown")
	a.range_shape = AbilityData.RangeShape.STRAIGHT
	var shown := _shown(a)
	for prop in [&"area_of_effect", &"animation_path", &"charge_frame", &"impact_on_arrival"]:
		check(not shown.has(prop), "line: %s hidden" % prop)
	check(shown.has(&"max_range") and shown.has(&"impact_frame"), "line: length and strike frame still shown")

func _test_elevation_and_animation() -> void:
	var a := AbilityData.new()
	check(_shown(a).has(&"max_elevation_difference"), "elevation: limit shown by default")
	a.ignores_elevation = true
	check(not _shown(a).has(&"max_elevation_difference"), "elevation: limit hidden when ignored")

	var melee := AbilityData.new()
	var shown := _shown(melee)
	for prop in [&"animation_path", &"animation_fps", &"charge_frame", &"impact_on_arrival"]:
		check(not shown.has(prop), "no effect animation: %s hidden" % prop)
	check(shown.has(&"impact_frame"), "no effect animation: impact frame shown (caster's attack frame)")

	var shot := AbilityData.new()
	shot.animation_id = "arrow"
	check(_shown(shot).has(&"impact_frame"), "effect animation: impact frame shown")
	shot.impact_on_arrival = true
	check(not _shown(shot).has(&"impact_frame"), "impact on arrival: impact frame hidden")

func _test_real_abilities_load() -> void:
	var wind: AbilityData = load("res://Data/Abilities/Call_Wind/Call_Wind.tres")
	check(wind != null and not wind.strikes_actors, "Call Wind: loads, doesn't strike")
	check(not _shown(wind).has(&"base_hit_chance"), "Call Wind: hit chance hidden")
	for path in TestSuite.list_files("res://Data/Abilities", [".tres"]):
		var res = load(path)
		check(res is AbilityData, "abilities: %s still loads as AbilityData" % path.get_file())
