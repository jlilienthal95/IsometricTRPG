class_name Unit
extends BattleActor

# =============================================================================
# Unit — a player/enemy/neutral combatant.
#
# Adds everything BattleActor doesn't know about: MP, turn state (move/act),
# and the full attack/cast/hit/death animation set. HP mutation, effect
# storage, damage-number popups, and z-index are inherited unchanged.
#
# Follows BattleActor's three-layer split: DATA / ANIM / UNION. Every play_*
# function here is pure presentation — none of them touch `data`. See the
# note above the ANIMATIONS section for how the death-pose guard works now
# that play_death() no longer sets is_dead itself.
# =============================================================================

@onready var unit_visual_root: Node2D = $VisualRoot
@onready var unit_sprite: AnimatedSprite2D = $VisualRoot/UnitSprite
@onready var unit_shadow: Sprite2D = $VisualRoot/UnitSpriteShadow
@onready var unit_animation_player: AnimationPlayer = $UnitAnimation
@onready var gff_player: GFFPlayer = $VisualRoot/GFFPlayer

signal move_consumed
signal ability_consumed

const WATER_SHADER = preload("res://Assets/Shaders/Unit_Water.gdshader")

var _default_material: Material = null
var _under_water := false	# passing beneath a water tile one elevation up

# how its status effects look (bursts of each effect's animation, colour pulses)
var status_visuals: ActorStatusVisuals = null


# =============================================================================
# SETUP
# =============================================================================

func _ready() -> void:
	unit_sprite.material = unit_sprite.material.duplicate()
	_default_material = unit_sprite.material
	setup_lighting(unit_sprite)
	status_visuals = ActorStatusVisuals.new(unit_visual_root, unit_sprite)
	add_child(status_visuals)
	if data != null and is_alive():
		play_idle()

# initializes the unit with its data resource and places it at the given grid
# position. Sprite/frames/shadow are NOT touched here — they're already baked
# into whichever scene battle_scene._spawn_unit() instantiated.
func setup(unit_data: UnitData, start_position: Vector3i) -> void:
	data = unit_data
	grid_position = start_position
	_grid_ref = get_parent().get_node_or_null("BattleGrid")
	update_z_index()
	play_idle()


# =============================================================================
# DATA — MP and turn state. Units only; objects have neither.
# =============================================================================

func spend_mp(amount: int) -> void:
	if data.is_dead:
		return
	data.current_mp = maxi(0, data.current_mp - amount)

func restore_mp(amount: int) -> void:
	if data.is_dead:
		return
	data.current_mp = mini(data.max_mp, data.current_mp + amount)

func consume_move() -> void:
	if data.is_dead:
		return
	data.has_moved = true
	emit_signal("move_consumed")

func consume_ability() -> void:
	if data.is_dead:
		return
	data.has_acted = true
	emit_signal("ability_consumed")

func reset_turn() -> void:
	if data.is_dead:
		return
	data.has_moved = false
	data.has_acted = false

func reset_move() -> void:
	data.has_moved = false

func can_move() -> bool:
	return not data.has_moved and not data.is_dead

func can_act() -> bool:
	return not data.has_acted and not data.is_dead


# =============================================================================
# ANIM — pure presentation, no data mutation anywhere in this section.
#
# The old `if data.is_dead: return` guard is gone from the one-shot clips
# (death, hit, attack, cast): those are only ever played on deliberate
# request, so the caller's intent wins — that's what makes it possible to
# play a death animation without killing the unit, and to kill a unit
# without playing one.
#
# The guard is KEPT on the ambient locomotion clips (idle/walk/jump) because
# those get driven automatically by UnitMover and the turn loop, which would
# otherwise stomp a corpse's death pose back to standing. That's presentation
# logic reading state, not data mutation, so it stays on this side of the line.
# =============================================================================

func play_idle() -> void:
	if data.is_dead:
		return
	unit_sprite.play("idle")

func play_movement(type: MovementSequence.MovementType) -> void:
	if data.is_dead:
		return
	match type:
		MovementSequence.MovementType.WALK: unit_sprite.play("walk")
		MovementSequence.MovementType.FLY: unit_sprite.play("fly")
		MovementSequence.MovementType.SLIP: play_slip()
		MovementSequence.MovementType.PUSH: play_hit()
		#MovementSequence.MovementType.MAGNET: unit_sprite.play("magnet")
		_: unit_sprite.play("walk")

func play_jump() -> void:
	if data.is_dead:
		return
	unit_sprite.play("jump")

func play_attack() -> void:
	unit_sprite.play("attack")

# stronger attack variant, played instead of "attack" when the blow is lethal
# (chosen by UnitAbilityExecutor, which only picks it when it exists)
func play_attack_finisher() -> void:
	unit_sprite.play("attack_finisher")

func play_cast_spell() -> void:
	unit_sprite.play("cast_spell")

# true if the unit's sprite actually has the named animation — lets callers
# fall back gracefully instead of playing a missing clip
# waits until the sprite's current one-shot animation (attack, cast...) has
# played out. Returns at once for looping animations or when nothing plays, and
# stops waiting if something else replaces the animation (death, hit...), so it
# can never hang the way awaiting animation_finished alone could.
func wait_for_sprite_animation() -> void:
	var anim := unit_sprite.animation
	var frames := unit_sprite.sprite_frames
	if frames == null or not frames.has_animation(anim) or frames.get_animation_loop(anim):
		return
	while is_instance_valid(self) and unit_sprite.is_playing() and unit_sprite.animation == anim:
		await get_tree().process_frame

func has_sprite_animation(anim_name: String) -> bool:
	return unit_sprite.sprite_frames != null and unit_sprite.sprite_frames.has_animation(anim_name)

func play_slip() -> void:
	await play_death()

# starts the cast/attack animation the ability calls for. Timing (when the
# effect spawns, when the hit lands) is owned by UnitAbilityExecutor; use
# wait_for_sprite_animation() to wait for the swing to finish.
func play_attack_animation(unit_anim: AbilityData.UnitAnimation) -> void:
	match unit_anim:
		AbilityData.UnitAnimation.CAST_SPELL: play_cast_spell()
		AbilityData.UnitAnimation.ATTACK: play_attack()
		AbilityData.UnitAnimation.ATTACK_FINISHER: play_attack_finisher()
		_: play_attack()  # default fallback

# plays the hit reaction and returns to idle. play_idle()'s own is_dead guard
# handles the case where something killed the unit while this was in flight.
func play_hit() -> void:
	unit_sprite.play("hit")
	await unit_sprite.animation_finished
	play_idle()

# leans back from the attacker, whom the unit has turned to face
func play_missed() -> void:
	var facing_left := unit_visual_root.scale.x < 0
	unit_animation_player.play("missed_face_left" if facing_left else "missed")
	await unit_animation_player.animation_finished
	play_idle()

# plays the death animation and leaves the unit in its final pose. Does NOT
# mark the unit dead — BattleActor._defeat() calls mark_dead() before this.
func play_death() -> void:
	unit_sprite.play("death")
	await unit_sprite.animation_finished

func play_recover() -> void:
	unit_sprite.play_backwards("death")
	await unit_sprite.animation_finished

var _flash_tween: Tween = null

func _play_hit_feedback() -> void:
	gff_player.play("flash_and_particles")
	_flash_red()

# restarts on every hit, so blows landing close together each show
func _flash_red() -> void:
	if unit_sprite.material == null:
		return
	if _flash_tween != null:
		_flash_tween.kill()
	var set_flash := func(v: float): unit_sprite.material.set_shader_parameter("flash_amount", v)
	_flash_tween = create_tween()
	_flash_tween.tween_method(set_flash, 0.0, 1.0, 0.05)
	_flash_tween.tween_method(set_flash, 1.0, 0.0, 0.15)

# status-effect visuals: the look lives in ActorStatusVisuals
func play_effect_apply_animation(effect_id: EffectId.Id) -> void:
	if is_alive():
		await status_visuals.show_effect(effect_id)

func play_effect_remove_animation(effect_id: EffectId.Id) -> void:
	await status_visuals.hide_effect(effect_id)

func _get_damage_anim_player() -> AnimationPlayer:
	return unit_animation_player


# =============================================================================
# APPEARANCE
# =============================================================================

# faces the unit toward another cell (a step it's taking, a caster it dodges).
# The heading is read on the ground (Direction.between), so a change of
# elevation never skews it; NW/SW are screen-left (sprite flipped), NE/SE
# screen-right. Same ground: the facing is left as it is.
func set_facing_toward(from_cell: Vector3i, to_cell: Vector3i) -> void:
	var heading := Direction.between(from_cell, to_cell)
	if heading == Direction.NONE:
		return
	set_facing(Direction.is_screen_left(heading))

# flips the unit horizontally to face the direction of movement
func set_facing(flip: bool) -> void:
	unit_visual_root.scale.x = -1 if flip else 1

func on_terrain_changed(terrain_type: int) -> void:
	if terrain_type == BattleTileData.TerrainType.WATER:
		_apply_water_effect()
	else:
		_remove_water_effect()

func _apply_water_effect() -> void:
	_under_water = true
	_on_footing_changed()

func _remove_water_effect() -> void:
	_under_water = false
	_on_footing_changed()

# no shadow beneath water, whether passing under it or wading in it
func _on_footing_changed() -> void:
	unit_shadow.visible = not _under_water and wade_depth <= 0.0
