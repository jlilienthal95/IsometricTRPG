class_name ActorStatusVisuals
extends Node

# =============================================================================
# ActorStatusVisuals — how an actor LOOKS while it carries status effects.
#
# Pure presentation: it never reads or changes effect state. The actor tells it
# when an effect lands (show_effect) and when it goes (hide_effect); everything
# else is decided here:
#   - the effect's "<effect>_unit" animation (from its EffectSceneRegistry
#     scene), stood upright on the actor's sprite and looping for as long as
#     the effect lasts. Those listed in BURSTING instead play in bursts: once
#     through, hidden for BURST_INTERVAL seconds (random in the range), again
#   - a soft colour wash on the sprite for effects listed in TINTS, pulsing for
#     as long as the effect lasts (the sprite shader's tint_amount / tint_color)
#
# Lives as a child of the actor; it draws into the visual root and the sprite
# it was given.
# =============================================================================

const BURSTING: Array[EffectId.Id] = [EffectId.Id.ELECTRIFIED]
const BURST_INTERVAL := Vector2(1.0, 3.0)	# seconds of rest between bursts
const TINTS := {
	EffectId.Id.ELECTRIFIED: Color(0.45, 0.72, 1.0),
}
const TINT_PEAK := 0.28			# strongest wash at the top of a pulse (shader tint_amount)
const TINT_PULSE_SECONDS := 1.6	# one full fade up and back down
const FADE_SECONDS := 0.2		# an animation fading in as the effect lands, out as it goes
# where an effect's animation sits when the default (mid-body, over the sprite)
# is wrong for it. Smoke rises from behind the shoulders
const PLACEMENT := {
	EffectId.Id.BURNING: { "height": Constants.TILE_ORIGIN_OFFSET + 10, "z": -1 },
}

var _visual_root: Node2D = null		# the animations are added here (flips with the actor)
var _sprite: CanvasItem = null		# the sprite whose shader takes the tint
var _shown: Array[EffectId.Id] = []	# every effect currently shown, in the order it landed
var _animations: Dictionary = {}		# EffectId.Id -> AnimatedSprite2D
var _tint_tween: Tween = null

func _init(visual_root: Node2D = null, sprite: CanvasItem = null) -> void:
	name = "StatusVisuals"
	_visual_root = visual_root
	_sprite = sprite

func is_showing(effect_id: EffectId.Id) -> bool:
	return _shown.has(effect_id)

# the animation playing for an effect, or null (none, or the effect has no scene)
func animation_for(effect_id: EffectId.Id) -> AnimatedSprite2D:
	return _animations.get(effect_id)

# an effect landed: start its tint and its animation. Showing one that's already
# shown (a reapplied effect) changes nothing.
func show_effect(effect_id: EffectId.Id) -> void:
	if _shown.has(effect_id):
		return
	_shown.append(effect_id)
	_refresh_tint()
	var visual := _spawn_animation(effect_id)
	if visual == null:
		return
	_animations[effect_id] = visual
	var tween = create_tween()
	tween.tween_property(visual, "modulate:a", 1.0, FADE_SECONDS)
	await tween.finished

# the effect is gone: fade its animation out and drop its tint
func hide_effect(effect_id: EffectId.Id) -> void:
	_shown.erase(effect_id)
	_refresh_tint()
	var visual = _animations.get(effect_id)
	_animations.erase(effect_id)
	if visual == null or not is_instance_valid(visual):
		return
	var tween = create_tween()
	tween.tween_property(visual, "modulate:a", 0.0, FADE_SECONDS)
	await tween.finished
	visual.queue_free()

# =============================================================================
# ANIMATION BURSTS
# =============================================================================

# the effect's "<effect>_unit" animation, placed and started, or null when the
# effect has no scene or the scene has no such animation
func _spawn_animation(effect_id: EffectId.Id) -> AnimatedSprite2D:
	var scene_file: PackedScene = EffectSceneRegistry.get_scene(effect_id)
	if scene_file == null or _visual_root == null:
		return null
	var anim := str(EffectId.Id.keys()[effect_id]).to_lower() + "_unit"
	var visual := scene_file.instantiate() as AnimatedSprite2D
	if visual == null or not visual.sprite_frames.has_animation(anim):
		if visual != null:
			visual.queue_free()
		return null
	visual.autoplay = ""	# the tile scene autoplays its own loop; bursts are started below
	_visual_root.add_child(visual)
	visual.modulate.a = 0.0
	# the scene is shared with the tile visual, which is turned 90 degrees to
	# lie along the tile; on an actor the animation stands as drawn
	visual.rotation = 0.0
	visual.global_position = _visual_root.get_parent().global_position
	var placement: Dictionary = PLACEMENT.get(effect_id, { "height": Constants.UNIT_EFFECT_OFFSET, "z": 1 })
	visual.global_position.y -= placement["height"]
	visual.z_as_relative = true
	visual.z_index = placement["z"]	# relative to the sprite, a sibling at 0
	if BURSTING.has(effect_id):
		# one pass per burst: stop at the end of the loop, hide, wait, play again
		visual.animation_looped.connect(func(): _rest(visual))
		visual.animation_finished.connect(func(): _rest(visual))
	visual.play(anim)
	return visual

# a burst just ended: hide until the next one
func _rest(visual: AnimatedSprite2D) -> void:
	if not is_instance_valid(visual) or not visual.is_playing():
		return
	visual.stop()
	visual.visible = false
	await get_tree().create_timer(randf_range(BURST_INTERVAL.x, BURST_INTERVAL.y)).timeout
	if is_instance_valid(visual) and not visual.is_queued_for_deletion():
		visual.visible = true
		visual.frame = 0
		visual.play()

# =============================================================================
# TINT PULSE
# =============================================================================

# pulses the sprite in the colour of the first tinted effect shown, or clears
# the wash when none is left
func _refresh_tint() -> void:
	var color = null
	for effect_id in _shown:
		if TINTS.has(effect_id):
			color = TINTS[effect_id]
			break
	if _tint_tween != null:
		_tint_tween.kill()
		_tint_tween = null
	var mat := _sprite.material as ShaderMaterial if _sprite != null else null
	if mat == null:
		return
	if color == null:
		mat.set_shader_parameter("tint_amount", 0.0)
		return
	mat.set_shader_parameter("tint_color", color)
	_tint_tween = create_tween().set_loops()
	_tint_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	var set_amount := func(v: float): mat.set_shader_parameter("tint_amount", v)
	_tint_tween.tween_method(set_amount, 0.0, TINT_PEAK, TINT_PULSE_SECONDS / 2.0)
	_tint_tween.tween_method(set_amount, TINT_PEAK, 0.0, TINT_PULSE_SECONDS / 2.0)
