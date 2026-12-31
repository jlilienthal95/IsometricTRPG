class_name ProjectileVisual
extends AbilityVisual

# A generic projectile: travels in a straight line from spawn to target at a
# constant rate (no arc) — for effects where ArrowVisual's parabolic arc
# doesn't apply (e.g. a bolt of magic).
#
# Its animation starts at SPAWN, so the ability's charge frames play at the
# caster before it flies, and impact_frame counts from that same frame 0.

func _on_spawned(ability: AbilityData) -> void:
	_start_animation(ability)

func travel(target_pos: Vector2, ability: AbilityData, camera: BattleCamera) -> void:
	_start_animation(ability)	# no-op when spawn already started it
	# it launches on time; only the camera lingers on the caster
	if drives_camera:
		create_tween().tween_callback(camera.follow.bind(self)).set_delay(IMPACT_HOLD_SECONDS)
	var distance = global_position.distance_to(target_pos)
	var duration = _calc_duration(distance, ability)
	var tween = create_tween()
	tween.tween_property(self, "global_position", target_pos, duration)
	await tween.finished
	await _wait_for_animation()
	visual_complete.emit()
	if drives_camera:
		camera.stop_following()
	queue_free()
