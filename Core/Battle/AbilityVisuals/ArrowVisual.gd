class_name ArrowVisual
extends AbilityVisual

# An arrow-type projectile: flies from the bow into the target's body on an arc,
# rotating to face its direction of travel along the way.

# where a unit's body is, from its position (which is down at its feet)
const BODY_CENTER := Vector2(0, -10)
# how far short of the body's center the tip stops: just inside the silhouette
const TIP_SHORT: float = 4.0
const MAX_ARC: float = 40.0		# height of a full-range sideways shot
const MIN_FLIGHT: float = 10.0	# a point blank shot still has to be seen moving

# The path of the middle of the sprite: { from, to, arc }.
# The arc is height, which is screen-up. A shot that is itself straight up or
# down the screen (a diagonal on the grid) has nowhere to bend: an arc there only
# made the arrow race, stall and swing about. So it fades out toward vertical.
static func flight(from: Vector2, target_pos: Vector2, tip_length: float, max_distance: float) -> Dictionary:
	var aim := target_pos + BODY_CENTER
	var line := aim - from
	var toward := line.normalized() if line != Vector2.ZERO else Vector2.RIGHT
	var reach := tip_length + TIP_SHORT
	# next to no room (height can put a target almost on top of the bow): a jab
	if line.length() < reach + MIN_FLIGHT:
		var stop := aim - toward * reach
		return { "from": stop - toward * MIN_FLIGHT, "to": stop, "arc": 0.0 }
	var arc := MAX_ARC * clampf(line.length() / max_distance, 0.0, 1.0) * absf(toward.x)
	# stop so the TIP ends in the body. The arrow arrives tipped down by the arc,
	# which moves the stopping point, which nudges the angle: a few rounds settle it
	var to := aim
	for i in 4:
		var arriving := (to - from + Vector2(0, 4.0 * arc)).normalized()
		to = aim - arriving * reach
	return { "from": from, "to": to, "arc": arc }

static func point_at(path: Dictionary, t: float) -> Vector2:
	var flat: Vector2 = path["from"].lerp(path["to"], t)
	return flat - Vector2(0, path["arc"] * 4.0 * t * (1.0 - t))

static func heading_at(path: Dictionary, t: float) -> Vector2:
	return path["to"] - path["from"] - Vector2(0, path["arc"] * 4.0 * (1.0 - 2.0 * t))

func travel(target_pos: Vector2, ability: AbilityData, camera: BattleCamera) -> void:
	_start_animation(ability)	# static sprite: marks the moment the flight begins
	var sprite: Sprite2D = get_child(0)
	var offset := sprite.position * scale	# the sprite sits off this node
	var tip_length := sprite.get_rect().size.x * sprite.scale.x / 2.0
	var max_range := ability.max_range * Constants.TILE_WORLD_SIZE
	var distance := global_position.distance_to(target_pos)
	var path := flight(global_position + offset, target_pos, tip_length, max_range)
	var duration = _calc_duration(distance, ability)

	# it flies on time; only the camera lingers on the caster
	if drives_camera:
		var chase := create_tween()
		chase.tween_interval(IMPACT_HOLD_SECONDS)
		chase.tween_callback(camera.follow.bind(self))
		chase.tween_callback(camera.zoom_for_projectile.bind(distance, max_range))

	var fly := func(t: float):
		var angle := heading_at(path, t).angle()
		# mirrored sprites need their rotation mirrored too, or the arrow
		# points backwards while still visually flipped
		sprite.rotation = PI - angle if scale.x < 0 else angle
		global_position = point_at(path, t) - offset
	fly.call(0.0)	# aimed from the first frame it is seen
	var tween = create_tween()
	tween.tween_method(fly, 0.0, 1.0, duration)
	await tween.finished
	visual_complete.emit()
	if drives_camera:
		camera.stop_following()
	queue_free()
