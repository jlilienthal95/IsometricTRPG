class_name InstantVisual
extends AbilityVisual

# An effect with no travel step at all: pans the camera to the target, plays
# one animation in place, then completes (e.g. a melee hit spark, a
# self-cast buff glow).
#
# Its animation starts only once the camera has ARRIVED at the target, and
# impact_frame counts from that moment, so the pan never eats into the hit.

func travel(target_pos: Vector2, ability: AbilityData, camera: BattleCamera) -> void:
	await get_tree().create_timer(IMPACT_HOLD_SECONDS).timeout
	await camera.pan_to(target_pos)
	global_position = target_pos
	_start_animation(ability)
	await _wait_for_animation()
	visual_complete.emit()
	queue_free()
