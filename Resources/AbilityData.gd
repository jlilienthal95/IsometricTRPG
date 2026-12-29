class_name AbilityData
extends Resource

enum AbilityType { PHYSICAL, MAGICAL, HEALING, STATUS, MOVEMENT }
enum Intent { OFFENSIVE, SUPPORT }
enum TargetType { SINGLE_ENEMY, SINGLE_ALLY, SELF, AREA_ENEMY, AREA_ALLY, AREA_ALL }
enum RangeShape { STRAIGHT, DIAGONAL, ALL_DIRECTIONS, CROSS, AREA }
enum AnimationPath { PROJECTILE, PROJECTILE_ARROW, INSTANT, PATH }
enum UnitAnimation { ATTACK, ATTACK_FINISHER, CAST_SPELL, }

@export var ability_name: String = ""
@export var ability_id: int = 0		# permanent, never reuse — used only for save serialization
@export var description: String = ""
@export var ability_type: AbilityType = AbilityType.PHYSICAL
@export var intent: Intent = Intent.OFFENSIVE
@export var effects: Dictionary[EffectId.Id, int] = {} # Effect: Turns
@export var target_type: TargetType = TargetType.SINGLE_ENEMY

# Cost
@export var mp_cost: int = 0
@export var jp_cost: int = 0		# job points, if you use that system

# Range
@export var min_range: int = 1
@export var max_range: int = 1	# for a STRAIGHT (line) ability: the line's length in tiles; big = to the map edge
# STRAIGHT: a line in one of the 4 cardinal directions, hitting every tile on it
# (AbilityLine). The other shapes aren't implemented yet: they target like ALL_DIRECTIONS.
@export var range_shape: RangeShape = RangeShape.ALL_DIRECTIONS
@export var area_of_effect: int = 0		# 0 = single tile, 1 = surrounding tiles, etc.

# Modifiers
@export var base_hit_chance: float = 1.0 # base hit chance as a percentage (1.0 = 100%, 0.85 = 85% etc.)
@export var base_crit_chance: float = 0.05 # base critical hit chance as a percentage
@export var ability_force: AbilityForce.Level = AbilityForce.Level.NONE # Defines pushing or explosive force

# Elevation rules
@export var ignores_elevation: bool = false
@export var max_elevation_difference: int = 2

# Effects
@export var base_power: float = 1	# damage or healing amount before modifiers
@export var element: ElementData.Element = ElementData.Element.NONE

# Animation
@export var animation_id: String = ""   # reference to which animation to play
# how the effect travels. A line ability (range_shape STRAIGHT) always travels
# its line tile by tile, whatever its effect scene (AbilityVisual path travel):
# set PATH on those for clarity. Otherwise the effect scene's script decides.
@export var animation_path: AnimationPath = AnimationPath.PROJECTILE
@export var animation_fps: float = 12.0	# fps of the EFFECT animation (charge_frame / impact_frame with an effect)
# Effect frames, counted from the effect animation's frame 0 (a projectile's
# starts when it spawns at the caster impact frame; an instant effect's starts
# once the camera reaches the target):
@export var charge_frame: int = 0		# effect frames played at the caster before it travels
# The frame this ability STRIKES. With an effect (animation_id): a frame of the
# effect animation at animation_fps. Without one (melee): a frame of the
# CASTER's attack animation at that sprite's own fps. 0 = melee hits at the
# job's caster impact frame. Ignored when impact_on_arrival is set.
# (Not to be confused with JobData.caster_impact_frames: the frame of the
# caster's animation that SPAWNS an effect, e.g. a staff hitting the ground.)
@export var impact_frame: int = 0
@export var unit_animation: UnitAnimation = UnitAnimation.ATTACK # e.g. "attack", "cast_spell", "shoot" — empty = default
@export var impact_on_arrival: bool = false  # true = damage resolves when visual reaches target
