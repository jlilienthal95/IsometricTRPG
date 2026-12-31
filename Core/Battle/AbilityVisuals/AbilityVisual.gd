class_name AbilityVisual
extends Node2D

# =============================================================================
# AbilityVisual — base for every ability's traveling effect visual
# (ArrowVisual, ProjectileVisual, InstantVisual...).
#
# spawn() and _calc_duration() are real, shared behavior every subclass gets
# for free. travel() is the one thing that's genuinely different per subclass
# (an arrow arcs, a generic projectile flies straight, an instant effect
# doesn't travel at all) — override it, but reuse _calc_duration() for the
# timing math rather than re-deriving the same formula (ArrowVisual used to
# do exactly that: copy-paste the same "0.625 + ratio * 0.4" line instead of
# calling this).
# =============================================================================

signal visual_complete
# emitted the moment the effect's own animation starts playing: frame 0 for
# AbilityData.charge_frame / impact_frame. Projectiles start at spawn (so their
# charge frames actually animate at the caster); instant effects start at the
# target once the camera has arrived. See has_started_animation().
signal animation_started

var _animation_started := false

# true once frame 0 has played (the executor checks this before awaiting
# animation_started, so it can't wait on a signal that already fired)
func has_started_animation() -> bool:
	return _animation_started

# plays the effect animation from frame 0 and announces it. Safe to call twice.
func _start_animation(ability: AbilityData) -> void:
	if _animation_started:
		return
	var sprite := get_node_or_null("AbilitySprite") as AnimatedSprite2D
	if sprite != null:
		sprite.play(ability.animation_id)
	_animation_started = true
	animation_started.emit()

# waits for the effect animation to finish, without hanging if it already did
# (awaiting animation_finished after the fact would wait forever). A LOOPING
# animation never finishes, so it doesn't wait at all.
func _wait_for_animation() -> void:
	var sprite := get_node_or_null("AbilitySprite") as AnimatedSprite2D
	if sprite == null or sprite.sprite_frames == null:
		return
	if sprite.sprite_frames.has_animation(sprite.animation) and sprite.sprite_frames.get_animation_loop(sprite.animation):
		return
	while is_instance_valid(sprite) and sprite.is_playing():
		await get_tree().process_frame

# override in subclasses to define travel behavior; the base implementation
# just completes immediately, for effects with no travel step at all
func travel(_target_pos: Vector2, _ability: AbilityData, _camera: BattleCamera) -> void:
	visual_complete.emit()

# shared travel-time formula: a short flat minimum (0.625s) plus a distance-
# scaled component, so a point-blank hit doesn't feel instant and a max-range
# hit doesn't take forever. Subclasses should call this, not re-derive it.
func _calc_duration(distance: float, ability: AbilityData) -> float:
	var max_range = ability.max_range * Constants.TILE_WORLD_SIZE
	var ratio = distance / max_range
	return 0.625 + ratio * 0.4

# off for an extra visual that shouldn't pull the camera (a volley's early arrows)
var drives_camera := true

# called at the caster impact frame: set initial position, facing (mirrored to
# match the caster's current facing), and draw above all terrain until travel
# repositions/removes this visual. Subclasses whose animation begins at the
# caster (charge-up, then fly) start it here via _on_spawned.
func spawn(caster_pos: Vector2, caster: Unit, ability: AbilityData) -> void:
	global_position = caster_pos
	scale.x = abs(scale.x) * caster.unit_visual_root.scale.x
	z_index = Constants.UNOCCLUDED_ACTOR_Z_INDEX
	_on_spawned(ability)

# override: what happens at spawn. Default: nothing (animation starts later).
func _on_spawned(_ability: AbilityData) -> void:
	pass

# =============================================================================
# PER-TILE PLAYBACK (line abilities)
# Any effect scene, whatever its script: the executor spawns one instance per
# tile of the line and calls play_on_tile, so the animation plays centered on
# each tile in turn. Each instance plays its animation once (one cycle of a
# looping one), then frees itself and emits visual_complete.
# =============================================================================

# fallback seconds between tiles when an ability sets no impact_frame
const TILE_STEP_SECONDS := 0.18
# how long the camera stays on the caster after the impact frame, so the pose
# is seen before the view leaves for the effect
const IMPACT_HOLD_SECONDS := 0.2

var _is_complete := false

func is_complete() -> bool:
	return _is_complete

func play_on_tile(world_pos: Vector2, ability: AbilityData) -> void:
	global_position = world_pos
	_start_animation(ability)
	await _wait_for_one_cycle()
	_is_complete = true
	visual_complete.emit()
	queue_free()

# one full playthrough: a one-shot runs until it finishes; a looping animation
# never finishes, so it plays for exactly one cycle (frames / fps)
func _wait_for_one_cycle() -> void:
	var sprite := get_node_or_null("AbilitySprite") as AnimatedSprite2D
	if sprite == null or sprite.sprite_frames == null or not sprite.sprite_frames.has_animation(sprite.animation):
		await get_tree().create_timer(TILE_STEP_SECONDS).timeout
		return
	var frames := sprite.sprite_frames
	if frames.get_animation_loop(sprite.animation):
		var fps := frames.get_animation_speed(sprite.animation) * maxf(sprite.speed_scale, 0.01)
		await get_tree().create_timer(frames.get_frame_count(sprite.animation) / maxf(fps, 0.01)).timeout
		return
	await _wait_for_animation()
