class_name UnitMover
extends Node

# Executes step-by-step grid movement for ANY battle actor — units walking,
# but also objects being pushed, rolled, or sliding on ice. Actors implement
# the shared movement interface (play_walk/play_jump/play_idle,
# set_facing_toward, update_z_index, on_terrain_changed);
# BattleObject stubs the visual calls it doesn't need.
#
# Movement runs as a QUEUE of MovementSequences rather than a single steps
# array. Effects that redirect movement (SlipperyHandler, and later knockback
# / magnetism / etc) call interrupt_with() to replace what's pending, instead
# of mutating in-flight state. Because a sequence always finishes its current
# step before the queue advances, nothing can re-enter mid-execution and no
# "am I currently slipping" flags are needed.

signal movement_complete(actor)

# beat held on a unit before it's slipped or shoved, so the player sees who
const FORCED_MOVE_PAUSE: float = 0.25
# a gust reaches each actor in turn: this long between one setting off and the next
const GUST_STAGGER: float = 0.08

var _grid: BattleGrid = null
var _effect_executor: EffectExecutor = null
var _is_moving: bool = false
var _get_world_pos: Callable
var _camera: BattleCamera = null

var _queue: Array[MovementSequence] = []
var _abort_current: bool = false
var _last_held := {}	# Unit -> the last cell it actually occupied this session

# True when the most recent movement session crossed a tile carrying a live
# (non-suppressed) effect — i.e. the actor struck a hazard along the way. Reset
# at the start of each movement session; read afterwards (e.g. to forbid undoing
# a move that already exposed the unit to a hazard). Committing to a risky path
# is a real decision — you don't get to take it back once it's paid off.
var struck_hazard: bool = false

# --- gathering (a gust moving many actors at once) ---
# While gathering, sequences are worked out on the grid at once with nothing
# shown, then play_together() acts them all out side by side. Damage is held
# back (see defer) so it lands after the movement, one hit at a time.
var _gathering: bool = false
var _tracks: Dictionary = {}		# actor -> Array[Vector3i] cells it passes through
var _riders: Dictionary = {}		# rider -> the object carrying it
var _deferred: Array[Callable] = []

# Direction of the step currently being executed. NONE means "not moving".
# Effects read this to know which way an actor was travelling when it entered
# their tile.
var direction: Direction.Cardinal = Direction.NONE

func setup(grid, effect_executor, get_world_pos: Callable, camera: BattleCamera) -> void:
	_grid = grid
	_effect_executor = effect_executor
	_get_world_pos = get_world_pos
	_camera = camera


# =============================================================================
# PUBLIC API
# =============================================================================

# Starts a prebuilt sequence from idle (append + drain). The sibling of
# interrupt_with_sequence, for effects that move a STANDING actor (a hit-slip,
# knockback) rather than redirecting one already in motion.
func start_sequence(actor, sequence: MovementSequence) -> void:
	_queue.append(sequence)
	if not _is_moving:
		await _drain_queue(actor)

# Moves `actor` next, in the session already running if there is one (after
# the sequence that's finishing now), else as a fresh session. For a push one
# movement sets off for ANOTHER actor (momentum passed to a unit it struck):
# queuing it keeps the whole chain one awaited session on the one mover.
func chain_sequence(actor, sequence: MovementSequence) -> void:
	sequence.actor = actor
	if _is_moving:
		_queue.append(sequence)
	else:
		await start_sequence(actor, sequence)

# Replaces everything still pending with a new sequence, and stops the current
# sequence after the step it's on finishes. This is what movement-modifying
# effects call — the actor abandons wherever it was headed and follows the new
# path instead. An effect passes its own id in suppressed_effects so the path
# it just built doesn't re-trigger it tile by tile.
func interrupt_with_sequence(sequence: MovementSequence) -> void:
	_queue.clear()
	_queue.append(sequence)
	_abort_current = true

func is_gathering() -> bool:
	return _gathering

# false if a move is already under way (that one plays out as usual)
func begin_gather() -> bool:
	if _is_moving or _gathering:
		return false
	_gathering = true
	_tracks = {}
	_riders = {}
	_deferred = []
	return true

# holds an action back until the gathered movement has been shown
func defer(action: Callable) -> void:
	_deferred.append(action)

# { "tracks", "riders", "deferred" } of everything worked out since begin_gather
func end_gather() -> Dictionary:
	_gathering = false
	return { "tracks": _tracks, "riders": _riders, "deferred": _deferred }

# acts out gathered tracks side by side at one pace, each setting off just after
# the one ahead of it, so they come to rest at different moments
func play_together(plan: Dictionary) -> void:
	var tracks: Dictionary = plan["tracks"]
	var longest := 0
	for actor in tracks:
		longest = maxi(longest, tracks[actor].size())
	if longest == 0:
		return
	var pace := MovementSequence.new()
	pace.steps.resize(longest)
	MovementEasing.gust(pace)
	var durations := pace.compute_step_durations(longest)

	var last: Tween = null	# the one that finishes last
	var last_ends := 0.0
	var order: Array = tracks.keys().filter(func(a): return is_instance_valid(a) and not tracks[a].is_empty())
	# front of the gust first, so nobody sets off into the one ahead
	order.sort_custom(func(a, b) -> bool: return _lead(a, tracks[a]) > _lead(b, tracks[b]))
	for rank in order.size():
		var actor: BattleActor = order[rank]
		var riders: Array = plan["riders"].keys().filter(func(r): return is_instance_valid(r) and plan["riders"][r] == actor)
		# where each rides relative to its carrier, which stays the same all the way
		var offsets: Array = riders.map(func(r): return _get_world_pos.call(r.grid_position) - _get_world_pos.call(actor.grid_position))
		var tween: Tween = actor.create_tween()
		var ends := rank * GUST_STAGGER
		if rank > 0:
			tween.tween_interval(ends)
		tween.tween_callback(actor.play_movement.bind(MovementSequence.MovementType.PUSH))
		var from: Vector3i = actor.get_meta("gather_from")
		var cells: Array = tracks[actor]
		for i in cells.size():
			tween.tween_callback(_enter_step.bind(actor, riders, from, cells[i], durations[i]))
			var target: Vector2 = _get_world_pos.call(cells[i])
			tween.tween_property(actor, "global_position", target, durations[i])
			for r in riders.size():
				tween.parallel().tween_property(riders[r], "global_position", target + offsets[r], durations[i])
			from = cells[i]
			ends += durations[i]
		if ends > last_ends:
			last_ends = ends
			last = tween
	if last != null and last.is_running():
		await last.finished

	for actor in tracks.keys() + plan["riders"].keys():
		if is_instance_valid(actor):
			actor.update_z_index()
			actor.play_idle()

# how far ahead an actor starts, along the way it's about to be pushed
func _lead(actor: BattleActor, cells: Array) -> int:
	var from: Vector3i = actor.get_meta("gather_from")
	var heading := Direction.to_vector(Direction.between(from, cells[0]))
	var ground := AbilityLine.footprint(from)
	return ground.x * heading.x + ground.y * heading.y

# the look of an actor as it starts on its way to the next cell
func _enter_step(actor: BattleActor, riders: Array, from: Vector3i, to: Vector3i, seconds: float) -> void:
	actor.step_footing(from, to, seconds)
	actor.z_index = DepthOrder.moving_actor_z(_grid, from, to)
	for rider in riders:
		rider.z_index = actor.z_index + DepthOrder.SLOT_RIDER - DepthOrder.SLOT_ACTOR
	actor.set_facing_toward(from, to)
	_update_water_state(actor, to)

# moves one gathered sequence on the grid; same contract as _execute_sequence
func _gather_sequence(actor, sequence: MovementSequence) -> bool:
	_abort_current = false
	if not _tracks.has(actor):
		_tracks[actor] = []
		actor.set_meta("gather_from", actor.grid_position)
	for step: MovementStep in sequence.steps:
		var from: Vector3i = actor.grid_position
		direction = Direction.between(from, step.cell)
		var rider: BattleActor = _grid.move_actor(actor, from, step.cell, actor is Unit)
		if rider != null:
			_riders[rider] = actor
		_tracks[actor].append(step.cell)
		await _apply_entry_effects(actor, step.cell, sequence.suppressed_effects)
		if _abort_current:
			_abort_current = false
			return false
	return true

# =============================================================================
# EXECUTION
# =============================================================================

func _drain_queue(actor) -> void:
	_is_moving = true
	# fresh movement session — forget any hazard struck on the previous one
	if not _gathering:
		struck_hazard = false
	var moved := [actor]	# everyone this session moved, to settle them at the end
	var stepped := false
	_last_held.clear()
	while not _queue.is_empty():
		var sequence: MovementSequence = _queue.pop_front()
		# a sequence may move someone else (the unit a slider struck)
		var who = sequence.actor if sequence.actor != null else actor
		if not moved.has(who):
			moved.append(who)
		# a slip or shove can hit anyone, anywhere on the map: get the camera
		# there first, then keep it with them for the whole slide
		var forced := sequence.movement_type != MovementSequence.MovementType.WALK
		if _gathering:
			if await _gather_sequence(who, sequence) and sequence.on_complete.is_valid():
				await sequence.on_complete.call()
			continue
		if forced:
			await _camera.pan_to(who.global_position)
			await get_tree().create_timer(FORCED_MOVE_PAUSE).timeout
			_camera.follow(who)	# not awaited: it tracks until stopped
		stepped = stepped or not sequence.steps.is_empty()
		var completed: bool = await _execute_sequence(who, sequence)
		if forced:
			_camera.stop_following()
		# on_complete fires ONLY for a sequence that ran to its natural end.
		# A sequence cut short by interrupt_with_sequence() (e.g. a slip
		# redirected by wind, or a walk redirected into a slip) is abandoned —
		# its callback (crash damage, recovery anim) must not fire, since it
		# never actually reached the outcome that callback represents.
		if completed and sequence.on_complete.is_valid():
			await sequence.on_complete.call()

	if _gathering:	# nothing has been shown: play_together does the rest
		direction = Direction.NONE
		_is_moving = false
		return

	# a session with nothing to walk would otherwise finish inside the call that
	# started it, before the caller is listening for movement_complete
	if not stepped:
		await Engine.get_main_loop().process_frame

	for who in moved:
		if is_instance_valid(who) and who is Unit:
			await _step_back_if_sharing(who)

	for who in moved:
		if is_instance_valid(who):
			who.play_idle()
	direction = Direction.NONE
	_is_moving = false
	emit_signal("movement_complete", actor)

# Runs one sequence to completion. Returns true if every step played out, or
# false if an entry effect interrupted it mid-flight (interrupt_with_sequence),
# so the caller knows whether the sequence's on_complete callback is meaningful.
func _execute_sequence(actor, sequence: MovementSequence) -> bool:
	_abort_current = false
	# The locomotion animation is started ONCE and left to run for the whole
	# run of steps, rather than restarted every step. This is what lets a
	# one-shot clip (a slip) play through instead of resetting to frame 0 each
	# tile, while a looping clip (walk) simply keeps looping. Jumps are discrete
	# hops, so each one replays and then hands back to the movement clip.
	var movement_playing := false
	# whole-path easing (if enabled) is pre-split into one duration per tile here,
	# so the loop below just reads durations[i] instead of the per-step fields
	var path_durations: Array[float] = []
	if sequence.uses_path_easing():
		path_durations = sequence.compute_step_durations(sequence.steps.size())
	for i in range(sequence.steps.size()):
		var step: MovementStep = sequence.steps[i]

		var from: Vector3i = actor.grid_position
		# read on the ground: an up/down step is still a plain cardinal heading
		direction = Direction.between(from, step.cell)

		# move_actor returns a rider (a unit carried on a walkable object's top)
		# when this actor is such an object — it's already been relocated on the
		# grid; we tween its world position alongside the object below.
		if actor is Unit and _grid.get_tile(from) != null and _grid.get_tile(from).unit_ref == actor:
			_last_held[actor] = from
		var rider: BattleActor = _grid.move_actor(actor, from, step.cell, actor is Unit)
		# during the step, draw at the LOWER of the two cells' z so the actor
		# doesn't pop in front of a wall before it has actually cleared it;
		# the destination's own z is applied once the tween lands (below)
		actor.z_index = DepthOrder.moving_actor_z(_grid, from, step.cell)
		if rider != null:	# drawn over its carrier the whole way, not just on arrival
			rider.z_index = actor.z_index + DepthOrder.SLOT_RIDER - DepthOrder.SLOT_ACTOR
		actor.set_facing_toward(from, step.cell)
		if step.is_jump:
			actor.play_jump()
			movement_playing = false
		elif not movement_playing:
			actor.play_movement(sequence.movement_type)
			movement_playing = true

		var target_pos: Vector2 = _get_world_pos.call(step.cell)
		var is_first := i == 0
		var duration: float
		var ease_type: Tween.EaseType
		var trans_type: Tween.TransitionType
		if not path_durations.is_empty():
			# whole-path easing: the profile lives in the per-tile durations, so
			# each hop is a plain linear tween of its computed length
			duration = path_durations[i]
			ease_type = Tween.EASE_IN_OUT
			trans_type = Tween.TRANS_LINEAR
		else:
			duration = sequence.first_step_duration if is_first else sequence.step_duration
			ease_type = sequence.first_step_ease if is_first else sequence.step_ease
			trans_type = sequence.first_step_trans if is_first else sequence.step_trans

		actor.step_footing(from, step.cell, duration)
		var tween = actor.create_tween()
		tween.set_ease(ease_type).set_trans(trans_type)
		tween.tween_property(actor, "global_position", target_pos, duration)
		# carry the rider in sync — same duration/shaping, its own target cell
		if rider != null:
			tween.parallel().tween_property(rider, "global_position", _get_world_pos.call(rider.grid_position), duration)
		await tween.finished
		actor.update_z_index()
		if rider != null:
			rider.update_z_index()
		if sequence.movement_type == MovementSequence.MovementType.WALK:
			_camera.pan_to(target_pos)	# forced moves are followed instead

		_update_water_state(actor, step.cell)

		# Tile-entry effects fire after the actor has actually arrived, on
		# EVERY tile — a slide still burns you, still gets caught by wind.
		# Only the interrupting effect itself is filtered out, per sequence.
		await _apply_entry_effects(actor, step.cell, sequence.suppressed_effects)

		# An entry effect may have called interrupt_with() just above; bail out
		# so the queue can advance to whatever it queued.
		if _abort_current:
			_abort_current = false
			return false

	return true

# a walk can be cut short (or aimed at a tile since taken) while passing through
# an ally: go back to the last tile the unit really held rather than share one
func _step_back_if_sharing(unit: Unit) -> void:
	var tile: BattleTileData = _grid.get_tile(unit.grid_position)
	if tile == null or tile.unit_ref == unit or not _last_held.has(unit):
		return
	var back: Vector3i = _last_held[unit]
	_grid.move_actor(unit, unit.grid_position, back)
	var tween := unit.create_tween()
	tween.tween_property(unit, "global_position", _get_world_pos.call(back), 0.15)
	await tween.finished
	unit.update_z_index()

func _apply_entry_effects(actor, cell: Vector3i, suppressed: Array[EffectId.Id]) -> void:
	if _effect_executor == null:
		return
	var tile: BattleTileData = _grid.get_tile(cell)
	if tile != null:
		if _tile_has_live_effect(tile, suppressed):
			struck_hazard = true
		await _effect_executor.apply_tile_entry_effects(actor, tile, suppressed)

# true if the tile carries any effect that would actually fire on entry — i.e.
# an active effect not being suppressed for this sequence (a slide suppresses
# the very effect that launched it, so those don't re-count as fresh strikes)
func _tile_has_live_effect(tile: BattleTileData, suppressed: Array[EffectId.Id]) -> bool:
	for instance in tile.active_effects:
		if not suppressed.has(instance.effect_id):
			return true
	return false
	
func world_position(cell: Vector3i) -> Vector2:
	return _get_world_pos.call(cell)

func is_moving() -> bool:
	return _is_moving

# dims/undims the actor when passing beneath a water tile one elevation up
func _update_water_state(actor, cell: Vector3i) -> void:
	var above := Vector3i(cell.x - 1, cell.y - 1, cell.z + 1)
	var above_tile: BattleTileData = _grid.get_tile(above)
	if above_tile != null and above_tile.terrain_type == BattleTileData.TerrainType.WATER:
		actor.on_terrain_changed(BattleTileData.TerrainType.WATER)
	else:
		actor.on_terrain_changed(BattleTileData.TerrainType.NORMAL)
