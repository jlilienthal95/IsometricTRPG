class_name EffectExecutor
extends Node

signal effect_resolved
# every removal, whatever the target and whether or not it has visuals, with
# why it went (the debug panel explains changes from this)
signal effect_removed(target, effect_id: EffectId.Id, reason: RemovalReason)

enum RemovalReason { EXPIRED, NEUTRALIZED }

var _grid: BattleGrid = null
var _unit_mover: UnitMover = null
var _camera: BattleCamera = null
var _director: CinematicDirector = null	# stages effect hits before they land; null (tests) = land at once
var _tile_visual_manager: TileVisualManager = null

func setup(grid: BattleGrid, mover: UnitMover, camera: BattleCamera, tile_visual_manager: TileVisualManager, director: CinematicDirector = null) -> void:
	_grid = grid
	_unit_mover = mover
	_camera = camera
	_tile_visual_manager = tile_visual_manager
	_director = director

# the single entry point for processing one tick on one target — applies, animates, resolves, in order.
# The handler's resolve is AWAITED: handlers spread fire, apply nested effects,
# and play animations; ticking must not race ahead and expire the instance
# while the handler is mid-flight.
func process_tick(target, instance: EffectInstance, context: EffectContext, decrement_duration: bool = true) -> void:
	instance.ticks_active += 1
	if decrement_duration and instance.rounds_remaining > 0:
		instance.rounds_remaining -= 1
	var handler = EffectRegistry.get_handler(instance.effect_id)
	if handler != null:
		await handler.resolve(target, instance, context)

	if instance.rounds_remaining == 0 and target.has_effect(instance.effect_id):
		await remove_effect(target, instance.effect_id, RemovalReason.EXPIRED)
	effect_resolved.emit()

# applies a new effect to a target (Unit, BattleObject, or BattleTileData),
# running immunity and neutralization checks and playing the apply animation.
# `context` describes what set the effect off (its heading, for one): pass the
# caller's when it has one; without it the effect gets a plain, heading-less one.
func apply_effect(target, effect_id: EffectId.Id, ticks: int = -1, context: EffectContext = null) -> void:
	if context == null:
		context = EffectContext.create(_grid, _unit_mover, self)
	if _is_immune(target, effect_id):
		# TODO: Is effect removed form immune target?
		await _play_immune_animation(target, effect_id)
		return
	var neutralized_effect = _check_neutralization(target, effect_id)
	if neutralized_effect != EffectId.Id.NONE:
		await remove_effect(target, neutralized_effect, RemovalReason.NEUTRALIZED)
	
	var is_new = not target.has_effect(effect_id)  # check BEFORE applying
	target.apply_effect(effect_id, ticks)
	var handler = EffectRegistry.get_handler(effect_id)
	var instance = target.get_effect(effect_id)
	# the effect sets itself up from the situation it landed in, on a first
	# application and a refresh alike (it decides what a refresh changes)
	if handler != null and instance != null:
		await handler.on_applied(target, instance, context, not is_new)
		await handler.on_landed(target, instance, context)
	if not is_new:
		# a refresh: no new visuals, no second immediate resolve. A tile still
		# redraws, in case the refresh changed what it shows (a gust's arrow).
		if target is BattleTileData and _tile_visual_manager != null:
			_tile_visual_manager.refresh(target)
		return
	var has_visuals: bool = EffectRegistry.has_visuals(effect_id)

	if target is BattleTileData:
		# visuals only gate presentation; whether the effect does its work does not
		if has_visuals:
			BattleEvents.tile_effect_applied.emit(target, effect_id, func(): await _play_apply_animation(target, effect_id))
		# run the handler immediately on first application so instant
		# propagation, conversion etc. fire without waiting for the next
		# terrain turn tick
		if instance != null and handler != null:
			await handler.resolve(target, instance, context)
	elif has_visuals:
		BattleEvents.effect_applied.emit(target, effect_id)
		await _play_apply_animation(target, effect_id)

# applies one effect to many tiles so they all fade in together. What the effect
# sets off (on_landed) waits until every tile is showing, then runs in the order
# given.
func apply_effect_to_tiles(tiles: Array[BattleTileData], effect_id: EffectId.Id, context: EffectContext) -> void:
	var handler := EffectRegistry.get_handler(effect_id)
	if handler == null:
		return
	var landed: Array[BattleTileData] = []
	var new_tiles := {}
	for tile in tiles:
		var neutralized := _check_neutralization(tile, effect_id)
		if neutralized != EffectId.Id.NONE:
			await remove_effect(tile, neutralized, RemovalReason.NEUTRALIZED)
		if not tile.has_effect(effect_id):
			new_tiles[tile] = true
		tile.apply_effect(effect_id)
		await handler.on_applied(tile, tile.get_effect(effect_id), context, not new_tiles.has(tile))
		landed.append(tile)

	for tile in landed:
		if _tile_visual_manager == null:
			break
		if new_tiles.has(tile) and EffectRegistry.has_visuals(effect_id):
			_play_apply_animation(tile, effect_id)	# not awaited: all at once
		_tile_visual_manager.refresh(tile)
	BattleEvents.tile_effects_applied.emit(landed, effect_id)
	if _tile_visual_manager != null:
		await get_tree().create_timer(TileVisualManager.FADE_IN_SECONDS).timeout

	# front of the gust first, so whoever is behind finds the room they leave
	var heading := Direction.to_vector(context.direction)
	landed.sort_custom(func(a: BattleTileData, b: BattleTileData) -> bool:
		return _along(a.cell, heading) > _along(b.cell, heading))
	await gust(func():
		for tile in landed:
			var instance := tile.get_effect(effect_id)
			if instance == null:
				continue
			if new_tiles.has(tile):
				await handler.resolve(tile, instance, context)
				instance = tile.get_effect(effect_id)
			if instance != null:
				await handler.on_landed(tile, instance, context)
		if effect_id == EffectId.Id.WINDY:
			await _blow_unsettled())

# removes one effect from many tiles so they all fade out together
func remove_effect_from_tiles(tiles: Array[BattleTileData], effect_id: EffectId.Id, reason: RemovalReason = RemovalReason.EXPIRED) -> void:
	var handler := EffectRegistry.get_handler(effect_id)
	var removed: Array[BattleTileData] = []
	for tile in tiles:
		var instance := tile.get_effect(effect_id)
		if instance == null:
			continue
		tile.remove_effect(effect_id)
		effect_removed.emit(tile, effect_id, reason)
		removed.append(tile)
		if handler != null:
			if handler.get_effect_config().reverts_terrain_on_removal:
				tile.restore_base_terrain()
			await handler.on_removed(tile, instance, EffectContext.create(_grid, _unit_mover, self), reason)
		if _tile_visual_manager != null:
			_play_remove_animation(tile, effect_id, reason)	# not awaited: all at once
			_tile_visual_manager.refresh(tile)
	if removed.is_empty():
		return
	BattleEvents.tile_effects_removed.emit(removed, effect_id, reason)
	if _tile_visual_manager != null:
		await get_tree().create_timer(TileVisualManager.FADE_IN_SECONDS).timeout

# =============================================================================
# SETTLING WIND — wind doesn't only act as it arrives. Once a tile is freed (a
# blocker walked, slid or was blown off it, an object was moved or destroyed),
# whoever the wind was holding against it gets carried on.
# =============================================================================

func has_unsettled_wind() -> bool:
	return not _next_to_blow({}).is_empty()

# pushes everyone the wind can now move, all in one gust
func settle_wind() -> void:
	await gust(_blow_unsettled)

# runs `work` (which pushes actors about) and then shows every push at once:
# the camera takes in all of them, they move together, and whatever damage it
# caused lands afterwards, one hit at a time
func gust(work: Callable) -> void:
	if _unit_mover == null or not _unit_mover.begin_gather():
		await work.call()
		return
	await work.call()
	var plan := _unit_mover.end_gather()
	var tracks: Dictionary = plan["tracks"]
	var moving: Array = tracks.keys().filter(func(a): return is_instance_valid(a) and not tracks[a].is_empty())
	var shot := not moving.is_empty() and _director != null and not _director.quick
	var fits := true
	if shot:
		var points: Array[Vector2] = []
		for actor in moving:
			points.append(actor.global_position)
			points.append(_unit_mover.world_position(tracks[actor].back()))
		fits = await _director.begin_group_shot(points)
		await get_tree().create_timer(UnitMover.FORCED_MOVE_PAUSE).timeout
		if not fits:
			_camera.follow(moving[0])	# too big for one frame: ride with the front
	await _unit_mover.play_together(plan)
	if shot and not fits:
		_camera.stop_following()
	for action in plan["deferred"]:
		await action.call()
	if shot:
		await _director.end_group_shot()

# pushes, front of the line first, until the wind can move nothing more. Wind
# doesn't let up: a unit that bumped another on and stopped short is carried on
# again. Nobody is blown from the same tile twice, so gusts facing each other
# can't go on forever
func _blow_unsettled() -> void:
	var blown := {}		# [actor, cell it was blown from] -> true
	var next := _next_to_blow(blown)
	while not next.is_empty():
		var actor: BattleActor = next["actor"]
		blown[[actor, actor.grid_position]] = true
		var handler := EffectRegistry.get_handler(EffectId.Id.WINDY)
		await handler.on_actor_entered_tile(actor, _grid.get_tile(actor.grid_position), next["wind"], EffectContext.create(_grid, _unit_mover, self))
		next = _next_to_blow(blown)
	if not blown.is_empty():
		_unit_mover.struck_hazard = true	# the move that set this off stands

# how far along a heading a cell lies
func _along(cell: Vector3i, heading: Vector3i) -> int:
	var ground := AbilityLine.footprint(cell)
	return ground.x * heading.x + ground.y * heading.y

# { "actor", "wind" } for something in the wind with room to go, or empty
func _next_to_blow(blown: Dictionary) -> Dictionary:
	if _grid == null or _unit_mover == null:
		return {}
	var best := {}
	var best_along := 0
	for cell in _grid.get_cells_with_effect(EffectId.Id.WINDY):
		var tile := _grid.get_tile(cell)
		if tile == null or not tile.has_effect(EffectId.Id.WINDY):
			continue
		var actor: BattleActor = tile.object_ref if tile.object_ref != null else tile.unit_ref
		if actor == null or blown.has([actor, actor.grid_position]):
			continue
		if actor is BattleObject and not actor.data.is_movable:
			continue
		var wind := tile.get_effect(EffectId.Id.WINDY)
		if wind.direction != Direction.NONE and not actor.data.immunities.has(EffectId.Id.FEATHER) \
				and ForcedMovement.has_room(_grid, cell, wind.direction):
			var along := _along(cell, Direction.to_vector(wind.direction))
			if best.is_empty() or along > best_along:
				best = { "actor": actor, "wind": wind }
				best_along = along
	return best

# calls apply effect once for the unit and once for the tile it occupies
func apply_effect_to_unit_and_tile(unit: Unit, effect_id: EffectId.Id, context: EffectContext) -> void:
	await apply_effect(unit, effect_id, -1, context)
	var tile = context.grid.get_tile(unit.grid_position)
	if tile != null:
		_tile_visual_manager.refresh(tile)
		await apply_effect(tile, effect_id, -1, context)

# removes an effect from a target — mutates, then plays the animation matching the reason
func remove_effect(target, effect_id: EffectId.Id, reason: RemovalReason = RemovalReason.EXPIRED) -> void:
	var handler = EffectRegistry.get_handler(effect_id)
	var instance = target.get_effect(effect_id)	# captured before removal for the hook
	target.remove_effect(effect_id)
	if instance != null:
		effect_removed.emit(target, effect_id, reason)

	# only run reversion/teardown if the effect was actually present
	if handler != null and instance != null:
		# a reversible terrain effect restores the tile's cached terrain as it
		# leaves (declarative — any such effect just sets the config flag)
		if target is BattleTileData and handler.get_effect_config().reverts_terrain_on_removal:
			target.restore_base_terrain()
			if _tile_visual_manager != null:
				_tile_visual_manager.refresh(target)
		# effect-specific teardown (e.g. FROZEN clearing the SLIPPERY it laid down)
		var context = EffectContext.create(_grid, _unit_mover, self)
		await handler.on_removed(target, instance, context, reason)

	var has_visuals: bool = EffectRegistry.has_visuals(effect_id)
	if has_visuals:
		if target is BattleTileData:
			BattleEvents.tile_effect_removed.emit(target, effect_id, reason, func(): await _play_remove_animation(target, effect_id, reason))
		else:
			BattleEvents.effect_removed.emit(target, effect_id, reason)
			await _play_remove_animation(target, effect_id, reason)

func apply_tile_entry_effects(actor: BattleActor, tile: BattleTileData, suppressed: Array[EffectId.Id] = []) -> void:
	if tile == null or tile.active_effects.is_empty():
		return
	var context = EffectContext.create(_grid, _unit_mover, self)
	for instance in tile.active_effects.duplicate():
		if suppressed.has(instance.effect_id):
			continue
		var handler = EffectRegistry.get_handler(instance.effect_id)
		if handler != null:
			await handler.on_actor_entered_tile(actor, tile, instance, context)

func apply_tile_event_effects(actor: BattleActor, event: TileEvent, tile: BattleTileData) -> void:
	if tile == null or tile.active_effects.is_empty():
		return
	var context = EffectContext.create(_grid, _unit_mover, self)
	for instance in tile.active_effects.duplicate():
		var handler = EffectRegistry.get_handler(instance.effect_id)
		if handler != null:
			await handler.on_tile_event(tile, event, instance, context)

func convert_terrain(tile: BattleTileData, new_terrain: BattleTileData.TerrainType, reversible: bool = false) -> void:
	tile.set_terrain(new_terrain, reversible)
	if _tile_visual_manager != null:
		_tile_visual_manager.refresh(tile)

# --- internals ---
func _is_immune(target, effect_id: EffectId.Id) -> bool:
	# units and objects share the immunities interface via their data resource;
	# tiles have no immunity concept
	if target is Unit or target is BattleObject:
		return target.data.immunities.has(effect_id)
	return false

func _check_neutralization(target, incoming_effect_id: EffectId.Id) -> EffectId.Id:
	var incoming_handler = EffectRegistry.get_handler(incoming_effect_id)
	if incoming_handler != null:
		for existing_effect in incoming_handler.get_neutralizes():
			if target.has_effect(existing_effect):
				return existing_effect
	return EffectId.Id.NONE

func _play_apply_animation(target, effect_id: EffectId.Id) -> void:
	var effect_name = EffectId.Id.keys()[effect_id]
	if target is BattleTileData and _tile_visual_manager != null:
		await _tile_visual_manager.play_effect_apply_animation(target, effect_id)
		_tile_visual_manager.refresh(target)
	elif target is Unit:
		await target.play_effect_apply_animation(effect_id)
	elif target is BattleObject and target.has_method("play_effect_apply_animation"):
		await target.play_effect_apply_animation(effect_id)

func _play_remove_animation(target, effect_id: EffectId.Id, reason: RemovalReason) -> void:
	var effect_name = EffectId.Id.keys()[effect_id]
	if target is BattleTileData and _tile_visual_manager != null:
		await _tile_visual_manager.play_effect_remove_animation(target, effect_id, reason)
		_tile_visual_manager.refresh(target)
	elif target is Unit:
		await target.play_effect_remove_animation(effect_id)

func _play_immune_animation(target, effect_id: EffectId.Id) -> void:
	pass
	
# effect damage and healing (ticks, crashes): the director gets the camera onto
# the actor first, then the hit lands (see CinematicDirector.stage)
func apply_damage(actor: BattleActor, amount: int, play_reaction: bool = true) -> void:
	if actor.data.is_dead:
		return
	if _unit_mover != null and _unit_mover.is_gathering():
		_unit_mover.defer(func():
			if is_instance_valid(actor):
				await apply_damage(actor, amount, play_reaction))
		return
	await _staged(actor, func(): await actor.apply_damage(amount, play_reaction))

func _staged(actor: BattleActor, action: Callable) -> void:
	if _director == null:
		await action.call()
	else:
		await _director.stage(actor, action)

func apply_heal(actor: BattleActor, amount: int) -> void:
	if actor.data.is_dead:
		return
	await _staged(actor, func(): await actor.apply_heal(amount))
