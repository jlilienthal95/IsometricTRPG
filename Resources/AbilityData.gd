@tool
class_name AbilityData
extends Resource

# One ability. The inspector is grouped (Identity, Targeting, Strike, Range,
# Animation), and a setting that can't matter for this ability is HIDDEN, so
# only what applies is on screen:
#
#   strikes_actors off ....... no hit roll at all: hit chance, crit chance,
#                              power and element go away
#   range_shape STRAIGHT ..... a line: area of effect, animation path, charge
#                              frame and impact-on-arrival go away (a line
#                              always travels tile by tile; max_range is its length)
#   ignores_elevation on ..... max elevation difference goes away
#   no animation_id .......... animation path, fps, charge frame and
#                              impact-on-arrival go away (impact_frame stays:
#                              without an effect it's a frame of the caster's attack)
#   impact_on_arrival on ..... impact_frame goes away (the hit lands on arrival)
#   not a line ............... effect_timing goes away (lines only, for now)
#
# Hidden settings keep their stored values; they're just not read. The rules
# live in applies() below, so code (and tests) can ask the same question the
# inspector does. @tool only so the inspector can run those rules.

enum AbilityType { PHYSICAL, MAGICAL, HEALING, STATUS, MOVEMENT }
enum Intent { OFFENSIVE, SUPPORT }
enum TargetType { SINGLE_ENEMY, SINGLE_ALLY, SELF, AREA_ENEMY, AREA_ALLY, AREA_ALL }
enum RangeShape { STRAIGHT, DIAGONAL, ALL_DIRECTIONS, CROSS, AREA }
enum AnimationPath { PROJECTILE, PROJECTILE_ARROW, INSTANT, PATH }
enum UnitAnimation { ATTACK, ATTACK_FINISHER, CAST_SPELL, }
# when a line's tile effects land: as the wave reaches each tile, or all at
# once after the whole animation has played (so nothing slips or gets pushed
# while the visual is still running)
enum EffectTiming { ON_IMPACT, AFTER_ANIMATION }

@export_group("Identity")
@export var ability_name: String = ""
@export var ability_id: int = 0		# permanent, never reuse — used only for save serialization
@export_multiline var description: String = ""
@export var ability_type: AbilityType = AbilityType.PHYSICAL
@export var intent: Intent = Intent.OFFENSIVE
@export var mp_cost: int = 0
@export var jp_cost: int = 0		# job points, if you use that system

@export_group("Targeting")
@export var target_type: TargetType = TargetType.SINGLE_ENEMY
@export var effects: Dictionary[EffectId.Id, int] = {} # Effect: Turns. Laid on every tile (and struck actor) the ability reaches
# Lines only. AFTER_ANIMATION: the whole line animates first, then its tile
# effects land (and whatever they set off: slips, gusts) all together
@export var effect_timing: EffectTiming = EffectTiming.ON_IMPACT
# Defines pushing or explosive force: carried by the impact event, whether or
# not the ability strikes actors
@export var ability_force: AbilityForce.Level = AbilityForce.Level.NONE

@export_group("Strike")
# Does the ability roll a hit against the units it reaches and deal damage (or
# heal)? Off: it only lays its effects on tiles: no roll, no miss, no damage.
@export var strikes_actors: bool = true:
	set(value):
		strikes_actors = value
		notify_property_list_changed()
@export var base_hit_chance: float = 1.0 # base hit chance as a percentage (1.0 = 100%, 0.85 = 85% etc.)
@export var base_crit_chance: float = 0.05 # base critical hit chance as a percentage
@export var base_power: float = 1	# damage or healing amount before modifiers
@export var element: ElementData.Element = ElementData.Element.NONE

@export_group("Range")
@export var min_range: int = 1
@export var max_range: int = 1	# for a STRAIGHT (line) ability: the line's length in tiles; big = to the map edge
# STRAIGHT: a line in one of the 4 cardinal directions, hitting every tile on it
# (AbilityLine). The other shapes aren't implemented yet: they target like ALL_DIRECTIONS.
@export var range_shape: RangeShape = RangeShape.ALL_DIRECTIONS:	# also shows/hides effect_timing
	set(value):
		range_shape = value
		notify_property_list_changed()
# STRAIGHT only. Two-step cast: pick a tile between min_range and max_range away,
# then a direction. The line is that tile's whole column, edge to edge.
@export var line_through_target: bool = false
@export var area_of_effect: int = 0		# 0 = single tile, 1 = surrounding tiles, etc.
@export var ignores_elevation: bool = false:
	set(value):
		ignores_elevation = value
		notify_property_list_changed()
@export var max_elevation_difference: int = 2

@export_group("Animation")
@export var unit_animation: UnitAnimation = UnitAnimation.ATTACK # e.g. "attack", "cast_spell", "shoot" — empty = default
@export var animation_id: String = "":   # reference to which animation to play
	set(value):
		animation_id = value
		notify_property_list_changed()
# how the effect travels. Otherwise the effect scene's script decides.
@export var animation_path: AnimationPath = AnimationPath.PROJECTILE
@export var animation_fps: float = 12.0	# fps of the EFFECT animation (charge_frame / impact_frame with an effect)
# Effect frames, counted from the effect animation's frame 0 (a projectile's
# starts when it spawns at the caster impact frame; an instant effect's starts
# once the camera reaches the target):
@export var charge_frame: int = 0		# effect frames played at the caster before it travels
@export var impact_on_arrival: bool = false:  # true = damage resolves when visual reaches target
	set(value):
		impact_on_arrival = value
		notify_property_list_changed()
# The frame this ability STRIKES. With an effect (animation_id): a frame of the
# effect animation at animation_fps. Without one (melee): a frame of the
# CASTER's attack animation at that sprite's own fps. 0 = melee hits at the
# job's caster impact frame.
# (Not to be confused with JobData.caster_impact_frames: the frame of the
# caster's animation that SPAWNS an effect, e.g. a staff hitting the ground.)
@export var impact_frame: int = 0

# --- which settings apply ------------------------------------------------------

func is_line() -> bool:
	return range_shape == RangeShape.STRAIGHT

func has_effect_animation() -> bool:
	return animation_id != ""

# whether `property` means anything for this ability as it's set up now
func applies(property: StringName) -> bool:
	match property:
		&"base_hit_chance", &"base_crit_chance", &"base_power", &"element":
			return strikes_actors
		&"area_of_effect":
			return not is_line()
		&"effect_timing", &"line_through_target":
			return is_line()
		&"max_elevation_difference":
			return not ignores_elevation
		&"animation_path", &"charge_frame", &"impact_on_arrival":
			return has_effect_animation() and not is_line()
		&"animation_fps":
			return has_effect_animation()
		&"impact_frame":
			return not impact_on_arrival or is_line() or not has_effect_animation()
	return true

# hides what doesn't apply from the inspector; the value is still saved
func _validate_property(property: Dictionary) -> void:
	if not applies(property.name):
		property.usage &= ~PROPERTY_USAGE_EDITOR
