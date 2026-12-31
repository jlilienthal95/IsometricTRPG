class_name BattleCamera
extends Camera2D

signal pan_settled
signal zoom_settled

@export var pan_speed: float = 0.3       # default seconds to pan to target
@export var follow_speed: float = 10.0   # follow re-pan interval reference — see follow()
@onready var cam_animation_player: AnimationPlayer = $AnimationPlayer

var _cursor: Node2D = null
var _follow_target: Node2D = null
var _following: bool = false

# owned tweens — one authority per animated property. Any call that wants to
# move position/zoom kills whatever tween currently owns that property first,
# so two movement commands can never fight over the same property on the
# same frame. This replaces the old _process-based follow, which had no way
# to yield priority to pan_to/zoom_for_projectile and silently fought them.
var _position_tween: Tween = null
var _zoom_tween: Tween = null

func _ready() -> void:
	make_current()

func setup(cursor: Node2D) -> void:
	_cursor = cursor

# =============================================================================
# POSITION
# =============================================================================

# pans to a fixed world position. Cancels any in-progress pan OR follow —
# whichever was last driving position, this call takes ownership.
func pan_to(target_pos: Vector2, duration: float = pan_speed) -> void:
	stop_following()
	cancel_pan()
	_position_tween = create_tween()
	_position_tween.tween_property(self, "position", target_pos, duration)
	_position_tween.finished.connect(func(): pan_settled.emit(), CONNECT_ONE_SHOT)
	await pan_settled
	
# stops whatever pan or follow step is moving the camera and releases anyone
# awaiting it. Every position change goes through here: killing a tween
# directly never emits its finished signal, and its waiter would hang forever.
func cancel_pan() -> void:
	if _position_tween != null and _position_tween.is_valid():
		_position_tween.kill()
		pan_settled.emit()
	
# continuously tracks a moving node (e.g. a flying projectile) by re-issuing
# short pans toward its current position every frame. This is now just a
# repeated, ownership-respecting pan rather than a separate _process authority —
# it goes through the same _position_tween slot, so nothing else can silently
# fight it, and pan_to()/snap_to() calling stop_following() first is always
# enough to take control back.
func follow(node: Node2D, speed: float = follow_speed) -> void:
	stop_following()
	_follow_target = node
	_following = true
	while _following and is_instance_valid(node):
		cancel_pan()
		_position_tween = create_tween()
		_position_tween.tween_property(self, "position", node.global_position, 1.0 / speed)
		_position_tween.finished.connect(func(): pan_settled.emit(), CONNECT_ONE_SHOT)
		# pan_settled, not the tween's finished: when a pan_to / snap_to takes
		# over, cancel_pan() releases this loop too, so it can see it's done
		await pan_settled
		await get_tree().process_frame

func stop_following() -> void:
	_following = false
	_follow_target = null
	
func stop_following_instant() -> void:
	stop_following()
	cancel_pan()

func snap_to(target_pos: Vector2) -> void:
	stop_following()
	cancel_pan()
	position = target_pos

# player-driven free pan (WASD). Nudges position by `offset` this frame, taking
# position ownership like snap_to — it kills any pan/follow tween so a scripted
# camera move (ability sequence, centering) and manual panning never fight. The
# CALLER is responsible for only invoking this when the player is allowed to
# drive the camera (see MouseDetectRect); a scripted pan_to/follow issued while
# the player isn't panning simply reclaims ownership on its next call.
func pan_manual(offset: Vector2) -> void:
	stop_following()
	cancel_pan()
	position += offset

# =============================================================================
# ZOOM
# =============================================================================

func _tween_zoom(target: Vector2, duration: float) -> void:
	_cancel_zoom()
	_zoom_tween = create_tween()
	_zoom_tween.tween_property(self, "zoom", target, duration)
	_zoom_tween.finished.connect(func(): zoom_settled.emit(), CONNECT_ONE_SHOT)
	await zoom_settled
	
func _cancel_zoom() -> void:
	if _zoom_tween != null and _zoom_tween.is_valid():
		_zoom_tween.kill()
		zoom_settled.emit()
	
	
const FRAME_MIN_ZOOM := 0.6				# wider would show past the background
const FRAME_MARGIN := Vector2(64, 72)	# room around the points for the sprites

# centres on the points and zooms out until they all show. False if even the
# widest zoom can't hold them
func frame(points: Array[Vector2]) -> bool:
	var bounds := Rect2(points[0], Vector2.ZERO)
	for point in points:
		bounds = bounds.expand(point)
	var needed := bounds.size + FRAME_MARGIN
	var view := get_viewport_rect().size
	var fit := minf(view.x / needed.x, view.y / needed.y)
	var amount := clampf(fit, FRAME_MIN_ZOOM, 1.0)
	_tween_zoom(Vector2(amount, amount), pan_speed)	# alongside the pan
	await pan_to(bounds.get_center())
	return fit >= FRAME_MIN_ZOOM

func zoom_in() -> void:
	await _tween_zoom(Vector2(1.5, 1.5), 0.3)

func zoom_for_projectile(distance: float, max_range: float) -> void:
	var zoom_amount = lerpf(1.5, 0.8, distance / max_range)
	await _tween_zoom(Vector2(zoom_amount, zoom_amount), 0.2)

func zoom_reset() -> void:
	await _tween_zoom(Vector2(1, 1), 0.3)

# =============================================================================
# EFFECTS
# =============================================================================

func play_shake() -> void:
	cam_animation_player.stop()	# a new impact restarts a shake still running
	cam_animation_player.play("shake")
	await cam_animation_player.animation_finished
