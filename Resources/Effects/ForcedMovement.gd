class_name ForcedMovement
extends RefCounted

# A reusable mechanism for shoving an actor along a direction — the shared core
# of a slip on ice, a wind gust, a magnetic pull/push. It is NOT an effect and
# NOT an EffectHandler; it's a service those handlers COMPOSE and drive. The
# mechanics are identical between them:
#
#   1. walk a straight line from the actor, one tile at a time, collecting steps
#      until the push ends (the owning effect decides when a tile lets it
#      continue via `continues_past`);
#   2. stops are either CLEAN (coasted to rest on valid ground) or a CRASH
#      (blocked by an edge, a step up, or another body);
#   3. hand the path to UnitMover as one sequence, suppressing the driving
#      effect so it can't re-trigger itself tile by tile;
#   4. on landing, optionally deal crash damage and play downed/rise animations;
#   5. Newton's cradle: running into a unit at rest passes the momentum on. The
#      slider stops on the tile before it, unhurt, and the struck unit slides
#      on the same way with the distance that was left, under the same rules
#      (so it can pass it on again). Only a body that CAN'T give way (wall or
#      edge right behind it) makes it a crash, and then both take the damage.
#
# The owning handler configures the fields below (plain data + a few Callables
# bound to its own methods) and calls execute(). Only the KNOBS differ between
# forces — everything mechanical lives here, once.
#
# NOTE: momentum / force-hierarchy arbitration (unit under wind AND on ice, or
# pulled by two magnets) is intentionally NOT solved here — each force acts in
# isolation. That resolution layer sits ABOVE this, deciding which force wins
# before execute() is called.

# --- configuration (set by the owning effect) ---
var movement_type: MovementSequence.MovementType = MovementSequence.MovementType.WALK
var suppressed_effects: Array[EffectId.Id] = []
var crash_multiplier: float = 0.0					# share of each body's max HP; 0 = a harmless bump
var transfers_momentum: bool = true				# a struck unit at rest slides on (see 5. above)
var moves_bodies: bool = false					# a fallen unit struck by the slider gives way too
var moves_objects: bool = false				# so does a movable object, rider and all
var continues_past: Callable = Callable()			# (tile: BattleTileData) -> bool; empty = always
var configure_sequence: Callable = Callable()		# (seq: MovementSequence) -> void
var on_downed: Callable = Callable()				# (actor) -> void, awaitable — fell in place
var on_rise: Callable = Callable()					# (actor) -> void, awaitable — got back up

# Shoves `actor` along `direction` for up to `max_tiles`. With room it slides and
# rises on landing; boxed in (empty path) it goes down on the spot. `redirect`
# picks the mover entry point: true interrupts an in-progress move (the actor
# walked into the force mid-move), false starts a fresh push (it was standing
# still when the force hit). Any momentum it passes on runs in the same
# movement session, so awaiting this awaits the whole chain.
func execute(actor: BattleActor, direction: Direction.Cardinal, max_tiles: int, context: EffectContext, redirect: bool) -> void:
	var seq: MovementSequence = _sequence_for(actor, direction, max_tiles, context)["sequence"]
	seq.actor = actor
	if redirect:
		context.mover.interrupt_with_sequence(seq)
	else:
		await context.mover.start_sequence(actor, seq)

# the movement for one actor's push, and (built ahead, recursively) the slide
# it hands on to whoever it runs into. Returns { sequence, gives_way }:
# gives_way = this push moves someone, here or further down the chain (a unit
# wedged between two others passes the momentum straight through, like the
# middle balls of the cradle)
func _sequence_for(actor: BattleActor, direction: Direction.Cardinal, max_tiles: int, context: EffectContext) -> Dictionary:
	var result := _build_path(actor, direction, max_tiles, context.grid, actor.grid_position)
	var path: Array[MovementStep] = result["path"]
	var crashed: bool = result["crashed"]
	var struck: BattleActor = result["struck"]

	# the struck unit takes over only if it has somewhere to go
	var handoff: MovementSequence = null
	if struck != null and transfers_momentum and result["remaining"] > 0:
		var next := _sequence_for(struck, direction, result["remaining"], context)
		if next["gives_way"]:
			handoff = next["sequence"]

	# always run as a movement sequence — even the empty (fall-in-place) case, so
	# routing it through the mover still aborts an in-progress walk (a shoved unit
	# can't keep strolling to where it was going).
	var falls_in_place := path.is_empty() and handoff == null
	var on_complete := func():
		if handoff != null:
			pass	# momentum passed on: the slider just stops, unhurt
		elif falls_in_place:
			if on_downed.is_valid():
				await on_downed.call(actor)
		elif crashed and crash_multiplier > 0.0:
			# play_reaction=false: keep the impact (shake, flash, number) but skip
			# the hit clip's return-to-idle, so the downed pose holds into the rise
			await context.executor.apply_damage(actor, EffectDamageResolver.portion(actor, crash_multiplier), false)
			# a body that couldn't give way feels the same impact
			if struck != null and is_instance_valid(struck) and struck.is_alive():
				await context.executor.apply_damage(struck, EffectDamageResolver.portion(struck, crash_multiplier))
		# a unit that only passed the momentum through never left its feet
		if on_rise.is_valid() and (not path.is_empty() or falls_in_place):
			await on_rise.call(actor)
		if handoff != null and is_instance_valid(struck):
			await context.mover.chain_sequence(struck, handoff)

	var seq := MovementSequence.create(path, suppressed_effects, on_complete)
	seq.movement_type = movement_type
	if configure_sequence.is_valid():
		configure_sequence.call(seq)
	return {"sequence": seq, "gives_way": not path.is_empty() or handoff != null}

# whether a push from `cell` could move a body at all: the first tile along it
# has to take it (the same rules _build_path stops on). `mover` doesn't count as
# in the way, for asking about a walk before it leaves its own tile
static func has_room(grid: BattleGrid, cell: Vector3i, direction: Direction.Cardinal, mover: BattleActor = null) -> bool:
	var next: Vector3i = cell + Direction.to_vector(direction)
	var tile: BattleTileData = grid.get_tile(next)
	return tile != null and tile.is_walkable and grid.height(next) <= grid.height(cell) and tile.object_ref == null \
		and (tile.unit_ref == null or tile.unit_ref == mover)

# Walks the push direction one tile at a time, collecting steps until it ends.
# Returns { path: Array[MovementStep], crashed: bool, struck: BattleActor or null,
# remaining: int }. crashed distinguishes an impact (blocked by terrain/actor)
# from coasting to a clean stop on valid ground (continues_past returned
# false); struck is the unit it ran into, if that's what stopped it, and
# remaining the tiles of push left over for it.
func _build_path(actor: BattleActor, direction: Direction.Cardinal, max_tiles: int, grid: BattleGrid, from: Vector3i) -> Dictionary:
	var path: Array[MovementStep] = []
	var moving := true
	var crashed := false
	var struck: BattleActor = null
	var offset := Direction.to_vector(direction)	# grid math from here on
	var curr_pos: Vector3i = from + offset

	while moving and path.size() < max_tiles:
		var curr_tile: BattleTileData = grid.get_tile(curr_pos)
		var prev_pos: Vector3i = curr_pos - offset

		# ran off the edge of the walkable grid
		if curr_tile == null or not curr_tile.is_walkable:
			crashed = true
			moving = false
			continue

		# can't be shoved up, even half a step (out of water, say); an object or another actor stops us dead.
		# In all three cases we stop BEFORE this tile, so nothing is appended.
		var rises := grid.height(curr_pos) > grid.height(prev_pos)
		if rises or curr_tile.object_ref != null \
				or (curr_tile.unit_ref != null and curr_tile.unit_ref != actor):
			crashed = true
			moving = false
			if not rises:
				struck = _struck_by(actor, curr_tile)
			continue

		path.append(_make_step(curr_pos, curr_tile, prev_pos))

		# landed on valid ground — does the force keep pushing past here? An empty
		# rule means "keep going" (a fixed-distance push runs until max_tiles).
		if continues_past.is_valid() and not continues_past.call(curr_tile):
			moving = false
			continue

		curr_pos += offset

	return { "path": path, "crashed": crashed, "struck": struck, "remaining": max_tiles - path.size() }

# what a push from `from` would do, without moving anyone:
# { "cell": where the actor ends up, "path": cells it crosses, "moved",
#   "damage": { actor: amount } of crashes, down the whole chain }
# Same path and momentum rules as execute(), for whoever needs to know ahead
func predict(grid: BattleGrid, actor: BattleActor, from: Vector3i, direction: Direction.Cardinal, max_tiles: int) -> Dictionary:
	var result := _build_path(actor, direction, max_tiles, grid, from)
	var cells: Array[Vector3i] = []
	for step: MovementStep in result["path"]:
		cells.append(step.cell)
	var end: Vector3i = from if cells.is_empty() else cells.back()
	var struck: BattleActor = result["struck"]
	if struck != null and transfers_momentum and result["remaining"] > 0:
		var next := predict(grid, struck, struck.grid_position, direction, result["remaining"])
		if next["moved"]:
			return { "cell": end, "path": cells, "moved": true, "damage": next["damage"] }
	var damage := {}
	if not cells.is_empty() and result["crashed"] and crash_multiplier > 0.0:
		damage[actor] = EffectDamageResolver.portion(actor, crash_multiplier)
		if struck != null and struck.is_alive():
			damage[struck] = EffectDamageResolver.portion(struck, crash_multiplier)
	return { "cell": end, "path": cells, "moved": not cells.is_empty(), "damage": damage }

# whoever on `tile` takes over the momentum of something running into it
func _struck_by(actor: BattleActor, tile: BattleTileData) -> BattleActor:
	var object := tile.object_ref
	if object != null:
		return object if moves_objects and object != actor and object.data.is_movable else null
	var body := tile.unit_ref
	if body is Unit and body != actor and (body.is_alive() or moves_bodies):
		return body
	return null

func _make_step(cell: Vector3i, tile: BattleTileData, from: Vector3i) -> MovementStep:
	var step := MovementStep.new()
	step.cell = cell
	step.is_jump = false
	step.terrain_type = tile.terrain_type
	step.elevation_delta = cell.z - from.z
	return step
