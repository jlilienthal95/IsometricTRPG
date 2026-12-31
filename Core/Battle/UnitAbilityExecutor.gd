class_name UnitAbilityExecutor
extends Node

signal ability_complete

var _grid: BattleGrid = null
var _unit_mover: UnitMover = null
var _is_executing: bool = false
var _caster: Unit = null
var _single_target = null	# Unit/BattleObject/BattleTile
# The tile data at the targeted cell, captured unconditionally regardless of
# whether an actor occupies it (unlike _single_target, which prefers the actor).
var _target_tile: BattleTileData = null
var _multi_target: Array = []
var _ability: AbilityData = null
var _action_resolver: ActionResolver = null
var _effect_executor: EffectExecutor = null
var _camera: BattleCamera = null
var _director: CinematicDirector = null
# The ability is resolved ONCE, up front (see _execute_sequence), so its outcome
# can drive the caster animation (finisher on a lethal blow) AND be applied later
# without re-rolling hit/crit. Null for tile targets, which don't resolve.
var _result: ActionResult = null
# The tile event fired at the moment of impact (drives passive terrain reactions
# like a slip on ice). Built up front in _execute_sequence, consumed in
# resolve_ability so it lands exactly when damage does.
var _tile_event: TileEvent = null
# Line abilities (AbilityLine / RangeShape.STRAIGHT): the tiles the line covers,
# in travel order, and its heading. Empty for every other ability.
var _line_cells: Array[Vector3i] = []
var _line_direction: Direction.Cardinal = Direction.NONE
# the one EffectContext every effect this cast applies receives (tile effects,
# rider effects, anything they set off). Its direction is the cast's heading:
# the line's for a line ability, caster -> target otherwise. Effects that care
# about a heading (WINDY) take it in on_applied; the rest never look.
var _effect_context: EffectContext = null

# initializes the executor with references it needs every battle
func setup(grid: BattleGrid, mover: UnitMover, director: CinematicDirector) -> void:
	_grid = grid
	_unit_mover = mover
	_director = director

# begins ability execution — guards against concurrent executions
func execute_ability(caster: Unit, target_cell: Vector3i, ability: AbilityData, camera: BattleCamera, action_resolver: ActionResolver, effect_executor: EffectExecutor, direction: Direction.Cardinal = Direction.NONE) -> void:
	if _is_executing:
		push_error("UnitAbilityExecutor: ability execution already in progress")
		return
	_is_executing = true
	_caster = caster
	_target_tile = _grid.get_tile(target_cell)	# always capture tile data at the targeted cell
	_single_target = _grid.get_actor_at(target_cell)	# units and objects are both valid targets
	# a dead unit still sits on its tile as a corpse, but for anything other than a
	# recovery ability it's treated as absent — the ability resolves against the
	# tile instead, so attacks pass through the body rather than "targeting" it
	# (and, in turn, can't be read as a lethal blow that triggers the finisher).
	if _single_target is Unit and not _single_target.is_alive() and not _is_recovery_ability(ability):
		_single_target = null
	if _single_target == null:
		_single_target = _target_tile
	_ability = ability
	_camera = camera
	_action_resolver = action_resolver
	_effect_executor = effect_executor

	# a line ability hits every tile of the chosen direction's line; the clicked
	# cell only picks the direction. Aim (facing, camera) at the line's first tile.
	_line_cells = []
	_line_direction = Direction.NONE
	if AbilityLine.is_column_ability(ability):
		# the chosen tile and direction define the column; aim at the chosen tile
		_line_direction = direction
		_line_cells = AbilityLine.column(_grid, target_cell, direction)
		_single_target = _target_tile
	elif AbilityLine.is_line_ability(ability):
		_line_direction = AbilityLine.direction_to(caster.grid_position, target_cell)
		_line_cells = AbilityLine.cells(_grid, caster.grid_position, _line_direction, ability)
		if not _line_cells.is_empty():
			_target_tile = _grid.get_tile(_line_cells[0])
			_single_target = _target_tile	# a tile: skips the single-target pre-resolve

	# populate multi-target for AoE abilities
	# TODO: expand to all cells within ability AoE range when AoE is implemented
	_multi_target.clear()
	if ability.target_type == AbilityData.TargetType.AREA_ENEMY or \
	   ability.target_type == AbilityData.TargetType.AREA_ALLY or \
	   ability.target_type == AbilityData.TargetType.AREA_ALL:
		if _single_target != null:
			_multi_target.append(_single_target)

	_execute_sequence()

	# all cinematic presentation is owned by the director — this executor only
	# choreographs the ability itself (animations, projectiles, resolution)
func _execute_sequence() -> void:
	await _director.begin_sequence(_caster)
	_face_target()
	
	_tile_event = TileEvent.create(TileEvent.Type.NONE, _caster, _ability.ability_force)
	_effect_context = EffectContext.create(_grid, _unit_mover, _effect_executor)
	_effect_context.direction = _cast_heading()
	if _ability.animation_path == AbilityData.AnimationPath.PROJECTILE:
		_tile_event.type = TileEvent.Type.PROJECTILE_LANDED

	# 0. resolve the outcome up front (actor targets only) so a lethal blow can
	#    swap to the finisher animation; the same result is reused at apply time
	#    An ability that doesn't strike actors never rolls (no miss, no damage)
	if _ability.strikes_actors and (_single_target is Unit or _single_target is BattleObject):
		_result = _action_resolver.resolve(_caster, _single_target, _ability)
		if not _result.is_miss:
			_tile_event.type = TileEvent.Type.ABILITY_HIT

	var caster_anim := _select_caster_animation()

	# the cast is paid for once, up front, whatever it targets: an actor, an
	# empty tile, or a whole line (the tile path used to return before paying)
	_caster.spend_mp(_ability.mp_cost)

	# 1. timing values up front (pure math lives in AbilityTiming, unit-tested).
	#    Two different frame settings, counted in two different animations:
	#    - caster impact frame (JobData.caster_impact_frames / unit override):
	#      a frame of the CASTER's animation where it triggers the effect (the
	#      staff hitting the ground). Effect abilities only.
	#    - ability impact_frame: the frame the ability STRIKES. With an effect,
	#      a frame of the effect's own animation; without one (melee), a frame
	#      of the caster's attack animation.
	var caster_anim_fps = _get_caster_anim_fps(caster_anim)
	var ability_anim_fps = _get_ability_anim_fps()
	var caster_impact_delay = AbilityTiming.frame_to_seconds(_caster.data.get_caster_impact_frame(caster_anim), caster_anim_fps)
	var charge_delay = AbilityTiming.frame_to_seconds(_ability.charge_frame, ability_anim_fps)
	var has_effect: bool = _ability_moves_camera()

	DebugLog.ability("fps: caster=%.1f ability=%.1f | caster_impact=%.3f charge=%.3f effect=%s" % [caster_anim_fps, ability_anim_fps, caster_impact_delay, charge_delay, has_effect])

	# 2. caster animation starts
	_caster.play_attack_animation(caster_anim)
	# Direct attacks spawn no travelling visual, so nothing else pans the camera
	# to the victim before the blow lands. Pan now, fire-and-forget, so it drifts
	# onto the target DURING the wind-up and is in focus by impact — no added delay.
	# Visual abilities (arrows/spells) move the camera themselves; leave those be
	# so we don't fight the projectile's follow().
	if not has_effect and _single_target != null:
		_camera.pan_to(_get_target_world_pos())

	if not _line_cells.is_empty():
		await _execute_line(caster_impact_delay)
	elif not has_effect:
		# melee: the hit lands on impact_frame of the caster's own animation
		# (falls back to the caster impact frame when the ability sets none)
		var hit_delay: float = AbilityTiming.melee_hit_delay(_ability.impact_frame, caster_anim_fps, caster_impact_delay)
		await _wait(hit_delay)
		await resolve_ability(_action_resolver)
	else:
		# 3. the effect spawns at the caster impact frame, after any earlier
		#    releases of a volley
		var waited := await _loose_volley(caster_anim, caster_anim_fps, caster_impact_delay)
		await _wait(caster_impact_delay - waited)
		var effect = _launch_effect()
		var visual_state := {"done": false}
		if effect != null:
			effect.visual_complete.connect(func(): visual_state["done"] = true)

		# 4. charge: a projectile's animation is already playing from spawn, so
		#    its charge frames animate at the caster before it flies
		await _wait(charge_delay)

		# 5. travel: fire and forget, runs independently of damage timing
		if effect != null:
			effect.travel(_get_target_world_pos(), _ability, _camera)

		if _ability.impact_on_arrival or effect == null:
			# 6. arrival-based: damage when the visual reaches the target
			if effect != null and not visual_state["done"]:
				await effect.visual_complete
			await resolve_ability(_action_resolver)
		else:
			# 7. frame-based: impact_frame counts from the effect animation's own
			#    frame 0. Projectiles started at spawn (charge already elapsed);
			#    instant effects start once the camera reaches the target.
			var elapsed: float = charge_delay
			if not effect.has_started_animation():
				await effect.animation_started
				elapsed = 0.0
			await _wait(AbilityTiming.effect_impact_delay(_ability.impact_frame, ability_anim_fps, elapsed))
			await resolve_ability(_action_resolver)
			if not visual_state["done"]:
				await effect.visual_complete

	# 8. clean up: let the swing / cast play out before idling. A hit's damage
	#    beat usually covers it, but a miss resolves instantly and used to cut
	#    the caster off at the impact frame (or at frame 0 with no impact frame)
	await _caster.wait_for_sprite_animation()
	_caster.play_idle()
	await _director.wait_until_idle()
	await _director.end_sequence()
	_camera.pan_to(_caster.global_position)
	_is_executing = false
	emit_signal("ability_complete")
	_clear_context()


func _apply_event_effects(actor, event: TileEvent, tile: BattleTileData) -> void:
	if _effect_executor == null or event == null:
		return
	if tile != null:
		await _effect_executor.apply_tile_event_effects(actor, event, tile)
	
# Swaps the plain ATTACK animation for ATTACK_FINISHER when the resolved blow
# will drop the target to 0 HP — but only if the caster actually has a finisher
# animation to play. Spells, non-lethal hits, and misses keep their authored
# animation.
func _select_caster_animation() -> AbilityData.UnitAnimation:
	if _ability.unit_animation != AbilityData.UnitAnimation.ATTACK:
		return _ability.unit_animation
	if not _is_lethal_result():
		return _ability.unit_animation
	if not _caster.has_sprite_animation("attack_finisher"):
		return _ability.unit_animation
	return AbilityData.UnitAnimation.ATTACK_FINISHER

# true when the pre-resolved hit will defeat a unit target this strike
func _is_lethal_result() -> bool:
	if _result == null or _result.is_miss:
		return false
	if _ability.ability_type == AbilityData.AbilityType.HEALING:
		return false
	if not _single_target is Unit:
		return false
	if not _single_target.is_alive():
		return false
	return _result.damage >= _single_target.data.current_hp

# recovery abilities (heals/revives) are the only actions that can meaningfully
# target a downed unit; every other ability treats a corpse as empty space.
func _is_recovery_ability(ability: AbilityData) -> bool:
	return ability.ability_type == AbilityData.AbilityType.HEALING

func _face_target() -> void:
	if _single_target == null:
		return
	var target_pos = _get_target_world_pos()
	_caster.set_facing(target_pos.x < _caster.global_position.x + 8.0)

# True when this ability spawns a travelling visual that pans/follows the camera
# to the target on its own (Instant/Arrow/Projectile all do). Mirrors the spawn
# condition in _launch_effect — a false here means a direct, visual-less attack,
# the one case where the executor must focus the target itself.
func _ability_moves_camera() -> bool:
	return _ability.animation_id != "" and AbilitySceneRegistry.SCENES.has(_ability.animation_id)

func _get_target_world_pos() -> Vector2:
	if _single_target is BattleActor:
		return _single_target.global_position
	elif _single_target is BattleTileData:
		var pos = get_parent().grid_to_world(_single_target.cell)
		return pos
	return Vector2.ZERO

# waits seconds of battle time (no-op for zero/negative: "already happened")
func _wait(seconds: float) -> void:
	if seconds > 0.0:
		await get_tree().create_timer(seconds / Engine.time_scale).timeout

# resolves the ability against its target(s).
# Damage flows exclusively through target.apply_damage — that single call
# mutates HP, announces the event (which the CinematicDirector turns into the
# camera shake), and plays the target's hit feedback. No separate shake /
# take_hit / HP bookkeeping calls to keep in sync.
func resolve_ability(action_resolver: ActionResolver) -> void:
		# tiles don't participate in hit/miss resolution — apply effects directly
	if _single_target is BattleTileData:
		if not _ability.effects.is_empty():
			for effect_id in _ability.effects.keys():
				await _effect_executor.apply_effect(_single_target, effect_id, -1, _effect_context)
		return
		
	if _single_target == null:
		return

	# no strike: the effects go on the target's tile only, as a line's would
	if not _ability.strikes_actors:
		var tile := _grid.get_tile(_single_target.grid_position)
		for effect_id in _ability.effects.keys():
			if tile != null:
				await _effect_executor.apply_effect(tile, effect_id, -1, _effect_context)
		return

	# reuse the outcome resolved in _execute_sequence (so hit/crit isn't re-rolled
	# and the finisher decision matches the damage actually dealt); fall back to a
	# fresh resolve only if we somehow arrived without one
	var result = _result if _result != null else action_resolver.resolve(_caster, _single_target, _ability)
	await _hit_actor(_single_target, result, _tile_event, _target_tile)

# applies one resolved result to one actor: damage or heal, the impact's terrain
# reaction (a slip on ice), the damage beat, then the ability's added effects
# (on a unit, also on its tile). A miss plays the dodge. Shared by single-target
# abilities and every actor a line passes over.
func _hit_actor(target: BattleActor, result: ActionResult, event: TileEvent, event_tile: BattleTileData) -> void:
	var tile = _grid.get_tile(target.grid_position)
	if not result.is_miss:
		if _ability.ability_type == AbilityData.AbilityType.HEALING:
			await target.apply_heal(result.damage)
		else:
			await target.apply_damage(result.damage)
			if _ability.intent == AbilityData.Intent.OFFENSIVE and target is Unit:
				BattleEvents.unit_attacked.emit(target, _caster)
			# passive terrain reactions (e.g. a slip on ice) fire at the instant
			# of impact, before rider effects — not on a trailing timer
			await _apply_event_effects(target, event, event_tile)
		await get_tree().create_timer(1).timeout

		# apply the ability's rider effects to the target and its tile
		if not _ability.effects.is_empty():
			for effect in _ability.effects.keys():
				if is_instance_valid(target):
					if target is Unit:
						await _effect_executor.apply_effect_to_unit_and_tile(target, effect, _effect_context)
					else:
						await _effect_executor.apply_effect(target, effect, -1, _effect_context)
				else:
					await _effect_executor.apply_effect(tile, effect, -1, _effect_context)
	else:
		if target is Unit:
			target.set_facing_toward(target.grid_position, _caster.grid_position)
			# awaited so the dodge finishes before the camera pans away
			await target.play_missed()

# =============================================================================
# LINE ABILITIES
# One effect instance per tile, each playing centered on its tile, in sequence
# down the line (any effect scene: AbilityVisual.play_on_tile). Each tile's hit
# lands on that instance's impact_frame (at animation_fps), and the next tile's
# instance starts at that same moment, so the effect rolls down the line like a
# wave. No impact_frame: TILE_STEP_SECONDS per tile. Everything on a tile is
# hit (rolled individually, each actor at most once, even if a knockback slides
# it further down the line), then the ability's effects land on the tile.
# charge_frame and impact_on_arrival don't apply to lines.
# =============================================================================
func _execute_line(caster_impact_delay: float) -> void:
	# the wave and the camera both leave together, a beat after the impact frame
	await _wait(caster_impact_delay + AbilityVisual.IMPACT_HOLD_SECONDS)
	var strike := AbilityTiming.frame_to_seconds(_ability.impact_frame, _get_ability_anim_fps())
	if strike <= 0.0:
		strike = AbilityVisual.TILE_STEP_SECONDS

	var hit := {}	# BattleActor -> true
	var parent = get_parent()
	var last_effect: AbilityVisual = null
	for cell in _line_cells:
		var world_pos: Vector2 = parent.grid_to_world(cell)
		_camera.pan_to(world_pos, strike)	# drift along with the wave
		var effect := _launch_effect()
		if effect != null:
			effect.play_on_tile(world_pos, _ability)
			last_effect = effect
		await _wait(strike)

		var tile := _grid.get_tile(cell)
		if _ability.strikes_actors:
			for actor in _grid.get_actors_stacked_at(cell):
				if hit.has(actor) or not is_instance_valid(actor) or not actor.is_alive():
					continue
				hit[actor] = true
				var result := _action_resolver.resolve(_caster, actor, _ability)
				var event := TileEvent.create(TileEvent.Type.NONE if result.is_miss else TileEvent.Type.ABILITY_HIT, _caster, _ability.ability_force)
				event.direction = _line_direction
				await _hit_actor(actor, result, event, tile)
		if _ability.effect_timing == AbilityData.EffectTiming.ON_IMPACT:
			await _lay_line_effects(tile)

	# let the last tile's animation play out before the sequence wraps up
	while last_effect != null and is_instance_valid(last_effect) and not last_effect.is_complete():
		await get_tree().process_frame

	# AFTER_ANIMATION: the visual is done, now the effects land. From the far
	# end back toward the caster, so whatever an effect sets off on a tile (a
	# gust shoving its occupant down the line) finds the rest of the line
	# already in place ahead of it, and the tiles ahead already cleared
	if _ability.effect_timing == AbilityData.EffectTiming.AFTER_ANIMATION:
		var tiles: Array[BattleTileData] = []
		for i in range(_line_cells.size() - 1, -1, -1):
			var line_tile := _grid.get_tile(_line_cells[i])
			if line_tile != null:
				tiles.append(line_tile)
		for effect_id in _ability.effects.keys():
			if EffectRegistry.get_handler(effect_id).get_effect_config().appears_all_at_once:
				await _effect_executor.apply_effect_to_tiles(tiles, effect_id, _effect_context)
			else:
				for line_tile in tiles:
					await _effect_executor.apply_effect(line_tile, effect_id, -1, _effect_context)

# the ability's effects on one tile of its line
func _lay_line_effects(tile: BattleTileData) -> void:
	if tile == null:
		return
	for effect_id in _ability.effects.keys():
		await _effect_executor.apply_effect(tile, effect_id, -1, _effect_context)

func _launch_effect() -> AbilityVisual:
	if _ability.animation_id == "" or not AbilitySceneRegistry.SCENES.has(_ability.animation_id):
		DebugLog.ability("no registered animation for ability '%s' — skipping visual" % _ability.animation_id)
		return null
	var effect = AbilitySceneRegistry.SCENES[_ability.animation_id].instantiate() as AbilityVisual
	if effect == null:
		push_error("UnitAbilityExecutor: effect scene root is not an AbilityVisual — check scene: " + _ability.animation_id)
		return null
	effect.visible = false
	get_parent().add_child(effect)
	effect.spawn(_caster.global_position, _caster, _ability)
	effect.visible = true
	return effect

# an animation that fires several times: a visual-only projectile at each
# release before the one that strikes. Returns how far into the animation it got
func _loose_volley(anim: AbilityData.UnitAnimation, fps: float, impact_delay: float) -> float:
	var waited := 0.0
	for frame in _caster.data.get_caster_volley_frames(anim):
		var at := AbilityTiming.frame_to_seconds(frame, fps)
		if at >= impact_delay:
			break
		await _wait(at - waited)
		waited = at
		var extra := _launch_effect()
		if extra != null:
			extra.drives_camera = false
			if _single_target is BattleActor:
				extra.visual_complete.connect(_single_target.play_impact_only)
			extra.travel(_get_target_world_pos(), _ability, _camera)
	return waited

func _travel_path(effect: Node2D, path: Array[Vector2] = []) -> void:
	pass # TODO: implement path-based travel
	
func _get_caster_anim_fps(anim: AbilityData.UnitAnimation) -> float:
	var sprite = _caster.get_node_or_null("VisualRoot/UnitSprite")
	if sprite is AnimatedSprite2D and sprite.sprite_frames != null:
		var anim_name = AbilityData.UnitAnimation.keys()[anim].to_lower()
		if sprite.sprite_frames.has_animation(anim_name):
			return sprite.sprite_frames.get_animation_speed(anim_name)
	return 12.0  # fallback if sprite or animation not found

func _get_ability_anim_fps() -> float:
	return _ability.animation_fps if _ability.animation_fps > 0 else 12.0

# which way this cast is heading: down its line, else from the caster toward
# the target. NONE only for a cast on the caster's own tile.
func _cast_heading() -> Direction.Cardinal:
	if _line_direction != Direction.NONE:
		return _line_direction
	if _target_tile != null:
		return Direction.between(_caster.grid_position, _target_tile.cell)
	return Direction.NONE

func _clear_context() -> void:
	_caster = null
	_single_target = null
	_target_tile = null
	_multi_target.clear()
	_ability = null
	_result = null
	_tile_event = null
	_line_cells = []
	_line_direction = Direction.NONE
	_effect_context = null
