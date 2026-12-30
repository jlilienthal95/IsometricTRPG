class_name CameraTests
extends TestSuite

# BattleCamera's position control, on the real class (not CameraDummy). The
# rule under test: whoever awaits a pan is always released, whether the pan
# finishes or something else takes the camera over. A pan killed without
# releasing its waiter is a permanent hang — the director's WINDY beat awaited
# a pan that Call Wind's line loop replaced, and the whole turn froze.

const SLOW := 1.0	# a pan long enough that the interruption lands mid-pan
const FAST := 0.05
const RELEASE_TIMEOUT := 0.5	# released "at once": well inside the slow pan

func _init() -> void:
	suite_name = "Camera"

func run() -> void:
	await _test_pan_completes()
	await _test_interrupt("pan_to", func(cam): cam.pan_to(Vector2(-50, 0), FAST))
	await _test_interrupt("snap_to", func(cam): cam.snap_to(Vector2(-50, 0)))
	await _test_interrupt("pan_manual", func(cam): cam.pan_manual(Vector2(5, 0)))
	await _test_interrupt("stop_following_instant", func(cam): cam.stop_following_instant())
	await _test_interrupt("follow", func(cam):
		var target := Node2D.new()
		cam.add_child(target)
		cam.follow(target))
	await _test_zoom_completes()
	await _test_zoom_interrupt("zoom_in", func(cam): cam.zoom_in())
	await _test_zoom_interrupt("zoom_reset", func(cam): cam.zoom_reset())
	await _test_zoom_interrupt("zoom_for_projectile", func(cam): cam.zoom_for_projectile(2.0, 4.0))
	await _test_pan_and_zoom_independent()

func _make_camera() -> BattleCamera:
	var cam := BattleCamera.new()
	var anim := AnimationPlayer.new()	# resolves the camera's @onready $AnimationPlayer
	anim.name = "AnimationPlayer"
	cam.add_child(anim)
	add_child(cam)
	return cam

# runs `await cam.pan_to(...)` in the background and reports when it returns
func _pan_in_background(cam: BattleCamera, target: Vector2, duration: float) -> Dictionary:
	var state := {"released": false}
	var run_pan := func():
		await cam.pan_to(target, duration)
		state["released"] = true
	run_pan.call()
	return state

func _test_pan_completes() -> void:
	var cam := _make_camera()
	var state := _pan_in_background(cam, Vector2(100, 40), FAST)
	var released: bool = await wait_until(func(): return state["released"], 1.0)
	check(released, "pan: an uninterrupted pan returns to its caller")
	check(cam.position.distance_to(Vector2(100, 40)) < 0.5, "pan: the camera ends on the target",
		"at %s" % str(cam.position))
	cam.queue_free()

# a slow pan is under way; `interrupt` takes the camera over. The slow pan's
# waiter must be released right away, not hang
func _test_interrupt(what: String, interrupt: Callable) -> void:
	var cam := _make_camera()
	var state := _pan_in_background(cam, Vector2(100, 40), SLOW)
	await get_tree().process_frame
	interrupt.call(cam)
	var released: bool = await wait_until(func(): return state["released"], RELEASE_TIMEOUT)
	check(released, "pan interrupted by %s releases whoever awaited it" % what,
		"still waiting %.1fs later (a killed tween never emits finished)" % RELEASE_TIMEOUT)
	cam.stop_following()
	cam.queue_free()
	await get_tree().process_frame

# --- zoom: same rule, own tween slot ---

func _zoom_in_background(cam: BattleCamera, target: Vector2, duration: float) -> Dictionary:
	var state := {"released": false}
	var run_zoom := func():
		await cam._tween_zoom(target, duration)
		state["released"] = true
	run_zoom.call()
	return state

func _test_zoom_completes() -> void:
	var cam := _make_camera()
	var state := _zoom_in_background(cam, Vector2(1.5, 1.5), FAST)
	var released: bool = await wait_until(func(): return state["released"], 1.0)
	check(released, "zoom: an uninterrupted zoom returns to its caller")
	check(cam.zoom.distance_to(Vector2(1.5, 1.5)) < 0.01, "zoom: the camera ends on the target zoom",
		"at %s" % str(cam.zoom))
	cam.queue_free()

func _test_zoom_interrupt(what: String, interrupt: Callable) -> void:
	var cam := _make_camera()
	var state := _zoom_in_background(cam, Vector2(2, 2), SLOW)
	await get_tree().process_frame
	interrupt.call(cam)
	var released: bool = await wait_until(func(): return state["released"], RELEASE_TIMEOUT)
	check(released, "zoom interrupted by %s releases whoever awaited it" % what,
		"still waiting %.1fs later" % RELEASE_TIMEOUT)
	cam.queue_free()
	await get_tree().process_frame

# pan and zoom run side by side: starting one must not cut the other short
func _test_pan_and_zoom_independent() -> void:
	var cam := _make_camera()
	var pan := _pan_in_background(cam, Vector2(100, 40), 0.3)
	var zoom := _zoom_in_background(cam, Vector2(1.5, 1.5), 0.3)
	await get_tree().process_frame
	check(not pan["released"] and not zoom["released"], "pan + zoom: neither cancels the other when both start")
	var both: bool = await wait_until(func(): return pan["released"] and zoom["released"], 1.5)
	check(both, "pan + zoom: both finish on their own")
	check(cam.position.distance_to(Vector2(100, 40)) < 0.5 and cam.zoom.distance_to(Vector2(1.5, 1.5)) < 0.01,
		"pan + zoom: both reach their targets", "position %s, zoom %s" % [cam.position, cam.zoom])
	cam.queue_free()
	await get_tree().process_frame
