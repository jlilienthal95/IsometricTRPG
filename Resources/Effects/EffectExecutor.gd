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
