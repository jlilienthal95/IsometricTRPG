class_name BattleActor
extends Node2D

# =============================================================================
# BattleActor — shared base for Unit and BattleObject.
#
# This class exists so that grid/turn/effect systems (UnitMover, EffectExecutor,
# BattleGrid, etc.) can treat units and battle objects identically wherever
# their behavior is genuinely identical.
#
# THREE-LAYER SPLIT — every state change in this file belongs to exactly one:
#   DATA   — mutates `data`, never touches visuals. Safe to call headlessly
#            (tests, AI lookahead, save/load, rewind).
#   ANIM   — plays visuals, never touches `data`. Safe to replay, skip, or
#            call out of order (previews, cutscenes, debug tools).
#   UNION  — the normal gameplay entry point: calls DATA then ANIM in the
#            right order and emits the right events.
#
# Callers should reach for the UNION function unless they specifically want
# one half without the other. Never mutate data.current_hp / data.is_dead
# directly from outside — go through the DATA functions so events stay honest.
# =============================================================================

@onready var damage_count: Control = $DamageCount/DamageLabel

var grid_position: Vector3i = Vector3i.ZERO
var data: BattleActorData = null

# Reference to the BattleGrid this actor is placed on, for occlusion lookups
# in update_z_index(). Subclasses must set this during their own setup().
var _grid_ref: BattleGrid = null

# Camera used for the impact shake that punctuates taking damage. Resolved
# lazily from the scene (sibling of every spawned actor) and cached; null in
# headless contexts (tests, AI lookahead), where apply_damage simply skips it.
var _camera_ref: BattleCamera = null


# =============================================================================
# DATA — pure state mutation. No visuals, no awaits, no scene-tree access.
# =============================================================================

# Applies a signed HP delta, clamped to [0, max_hp]. Returns the amount
# actually applied, which can differ from `delta` when clamping kicks in —
# callers use the return value for damage numbers so the popup matches what
# really happened rather than what was requested.
func modify_hp(delta: int) -> int:
	var before := data.current_hp
	data.current_hp = clampi(data.current_hp + delta, 0, data.max_hp)
	var applied := data.current_hp - before
	if applied != 0:
		BattleEvents.hp_changed.emit(self, applied, data.current_hp)
	return applied

func mark_dead() -> void:
	data.is_dead = true
	BattleEvents.actor_died.emit(self)

func mark_alive() -> void:
	data.is_dead = false

func is_alive() -> bool:
	return not data.is_dead


# =============================================================================
# EFFECTS — data layer. Both Unit and BattleObject store effects on `data`
# identically, so the default read/write path lives here. BattleObject
# overrides apply/remove to additionally register with the grid.
# =============================================================================

func has_effect(effect_id: EffectId.Id) -> bool:
	return data.has_effect(effect_id)

func get_effect(effect_id: EffectId.Id) -> EffectInstance:
	return data.get_effect(effect_id)

func apply_effect(effect_id: EffectId.Id, ticks: int = -1) -> void:
	if data.is_dead:
		return
	data.apply_effect(effect_id, ticks)

func remove_effect(effect_id: EffectId.Id) -> void:
	data.remove_effect(effect_id)


# =============================================================================
# ANIM — pure presentation. Never reads or writes `data`.
#
# Defaults are no-ops: Units override with real sprite playback, and
# BattleObjects genuinely have no locomotion animations, so the no-op default
# already IS their correct behavior.
# =============================================================================

# BattleActor
func play_movement(_type: MovementSequence.MovementType) -> void:
	pass

func play_idle() -> void:
	pass

func play_walk() -> void:
	pass

func play_jump() -> void:
	pass

# one-shot defeat visual. Does NOT mark the actor dead — see mark_dead().
func play_death() -> void:
	pass

# one-shot damage-reaction visual (flinch, flash, particles)
func play_hit() -> void:
	pass

func set_facing_toward(_from_cell: Vector3i, _to_cell: Vector3i) -> void:
	pass

func on_terrain_changed(_terrain_type: int) -> void:
	pass

# Floating damage/heal number. Takes the SIGNED hp delta as applied (negative
# for damage, positive for healing) and handles its own colouring, so callers
# can pass modify_hp()'s return value straight through.
func play_damage_count(hp_delta: int) -> void:
	if hp_delta > 0:
		damage_count.add_theme_color_override("font_color", Color(0.0, 0.74, 0.0, 1.0))
	else:
		damage_count.add_theme_color_override("font_color", Color("ff003b"))
	damage_count.text = str(absi(hp_delta))
	var anim_player := _get_damage_anim_player()
	if anim_player != null:
		anim_player.play("damage_count")

# hook: return the AnimationPlayer that owns this actor's "damage_count" clip
func _get_damage_anim_player() -> AnimationPlayer:
	return null


# =============================================================================
# UNION — the normal gameplay path. DATA first, then ANIM.
# =============================================================================

# play_reaction=false suppresses only the hit clip (which ends by returning to
# idle) — used when the caller already owns the actor's pose and idle would
# stomp it, e.g. crash damage mid-slip, where the fallen pose must hold until
# the recovery clip. Impact shake, flash, damage number, and death still play.
func apply_damage(amount: int, play_reaction: bool = true) -> void:
	if data.is_dead:
		return
	# The shake is the impact: it leads, and the damage tally + hit reaction land
	# on it. Owned here (not the CinematicDirector) so it's synchronous with the
	# blow instead of trailing a moment behind on the director's beat queue.
	await _play_impact()
	var applied := modify_hp(-amount)
	_play_hit_feedback()
	play_damage_count(applied)
	if data.current_hp == 0:
		# play_reaction=false also skips the death clip: the actor is already
		# collapsed in its slip/fall pose, which reads as dead, so replaying it
		# would only re-animate a body that's already down.
		await _defeat(play_reaction)
	elif play_reaction:
		await play_hit()

# the look of a blow without its damage or reaction: each early arrow of a volley
func play_impact_only() -> void:
	_play_impact()	# not awaited: the flash lands with the shake
	_play_hit_feedback()

# Camera shake marking the moment of impact. Awaited so the damage that follows
# is felt to land on it. No-op when no camera is reachable (headless).
func _play_impact() -> void:
	var cam := _get_camera()
	if cam != null:
		await cam.play_shake()

func _get_camera() -> BattleCamera:
	if _camera_ref == null:
		var parent := get_parent()
		if parent != null:
			_camera_ref = parent.get_node_or_null("BattleCamera")
	return _camera_ref

# Subclass hook: per-actor damage reaction (a unit flashes; an object doesn't).
# Fires at impact, right after the shake. Default no-op covers objects.
func _play_hit_feedback() -> void:
	pass

func apply_heal(amount: int) -> void:
	if data.is_dead:
		return
	var applied := modify_hp(amount)
	play_damage_count(applied)

# Shared defeat sequence: mark dead (data) -> announce -> play the visual
# (anim) -> subclass lifecycle cleanup. Kept as one function so the
# actor_defeated signal can't be skipped or double-fired by a subclass
# forgetting to call super(). play_anim=false skips only the death clip (the
# data/announce/lifecycle still run) for when the actor is already in a fallen
# pose the caller placed it in.
func _defeat(play_anim: bool = true) -> void:
	mark_dead()
	BattleEvents.actor_defeated.emit(self)
	if play_anim:
		await play_death()
	await _finalize_defeat()

# hook: post-death lifecycle (grid removal, queue_free). Data/lifecycle only,
# not visuals — those belong in play_death().
func _finalize_defeat() -> void:
	pass


# =============================================================================
# Z-INDEX — every actor draws below its lowest occluder, or above all terrain
# if nothing occludes it. Requires _grid_ref to be set by the subclass's setup().
# =============================================================================

func update_z_index() -> void:
	if _grid_ref == null:
		return
	# all rules (occlusion, standing on an object top) live in DepthOrder
	z_index = DepthOrder.actor_z(_grid_ref, grid_position)
	refresh_footing()


# =============================================================================
# FOOTING — how an actor sits on a half-step tile: cut off by the banks in
# front of it, and submerged if it's water. Pure presentation.
# =============================================================================

var wade_depth: float = 0.0		# pixels of the body below the water's surface
var _shadow_material: ShaderMaterial = null
var _wade_tween: Tween = null

# settles the look for the cell the actor is on (update_z_index calls this)
func refresh_footing() -> void:
	if _grid_ref == null:
		return
	var tile := _grid_ref.get_tile(grid_position)
	if _wade_tween != null:
		_wade_tween.kill()
	_apply_rim(Footing.rim(_grid_ref, tile))
	_set_wade_depth(float(tile.stand_drop() - tile.surface_drop) if tile != null else 0.0)

# the look on the way from one cell to the next, over `seconds`
func step_footing(from: Vector3i, to: Vector3i, seconds: float) -> void:
	if _grid_ref == null:
		return
	var a := _grid_ref.get_tile(from)
	var b := _grid_ref.get_tile(to)
	var rim := { "rim_on": false }
	if Footing.is_sunk(a) and Footing.is_sunk(b):
		rim = Footing.rim(_grid_ref, b)
	elif Footing.is_sunk(a) or Footing.is_sunk(b):
		# stay cut off while the other cell is behind; a step over the front
		# bank draws the actor in front of it
		var pit := a if Footing.is_sunk(a) else b
		var other := to if pit == a else from
		if other.x + other.y < pit.cell.x + pit.cell.y:
			rim = Footing.rim(_grid_ref, pit)
	_apply_rim(rim)
	var target := float(b.stand_drop() - b.surface_drop) if b != null else 0.0
	if _wade_tween != null:
		_wade_tween.kill()
	if target != wade_depth and is_inside_tree():
		_wade_tween = create_tween()
		_wade_tween.tween_method(_set_wade_depth, wade_depth, target, seconds)

func _apply_rim(rim: Dictionary) -> void:
	if _body_material != null:
		Footing.apply(_body_material, rim)
	var shadow := get_node_or_null("VisualRoot/UnitSpriteShadow") as CanvasItem
	if shadow == null or (_shadow_material == null and not rim["rim_on"]):
		return
	if _shadow_material == null:
		_shadow_material = ShaderMaterial.new()
		_shadow_material.shader = preload("res://Assets/Shaders/footing_clip.gdshader")
		shadow.material = _shadow_material
	Footing.apply(_shadow_material, rim)

func _set_wade_depth(depth: float) -> void:
	var changed := depth != wade_depth
	wade_depth = depth
	_update_waterline()
	set_process(depth > 0.0)
	if changed:
		_on_footing_changed()

# the surface is wade_depth above the feet, wherever the actor is just now
func _update_waterline() -> void:
	if _body_material == null:
		return
	_body_material.set_shader_parameter("wet", wade_depth > 0.0)
	_body_material.set_shader_parameter("waterline", global_position.y - wade_depth)

func _process(_delta: float) -> void:
	if wade_depth > 0.0:
		_update_waterline()

# hook for subclasses (a unit drops its shadow in water)
func _on_footing_changed() -> void:
	pass


# =============================================================================
# GROUND GLOW — tile lights don't touch actors. Instead each one is tinted by
# the light of the tile it occupies (driven by TileVisualManager), through the
# sprite's shader. Pure presentation.
# =============================================================================

var ground_glow: float = 0.0		# current strength, eased toward the tile's
var _body_material: ShaderMaterial = null

# call once from _ready with the sprite that shows the body
func setup_lighting(body: AnimatedSprite2D) -> void:
	_ignore_lights(self)
	var visual_root := get_node_or_null("VisualRoot")
	if visual_root != null:	# status visuals are added to it later
		visual_root.child_entered_tree.connect(_ignore_lights)
	if body == null or not body.material is ShaderMaterial:
		return
	_body_material = body.material
	var bounds := _body_bounds(body)
	_body_material.set_shader_parameter("glow_feet_y", bounds.end.y)
	_body_material.set_shader_parameter("glow_reach", maxf(1.0, bounds.size.y * EffectVisualStyle.ACTOR_GLOW_REACH))

# eases toward the glow of the tile underfoot; false once there's none left
func follow_ground_glow(color: Color, target: float, delta: float) -> bool:
	ground_glow = move_toward(ground_glow, target, delta * EffectVisualStyle.ACTOR_GLOW_FADE_SPEED)
	if _body_material != null:
		if target > 0.0:	# fading out keeps the colour it had
			_body_material.set_shader_parameter("glow_color", color)
		_body_material.set_shader_parameter("glow_amount", ground_glow)
	return ground_glow > 0.0 or target > 0.0

func _ignore_lights(node: Node) -> void:
	if node is CanvasItem and not node.name.ends_with("Shadow"):	# a shadow is part of the ground
		node.light_mask = 0
	for child in node.get_children():
		_ignore_lights(child)

# the drawn part of the first idle frame, in the sprite's own pixels
func _body_bounds(body: AnimatedSprite2D) -> Rect2:
	var animation: StringName = &"idle" if body.sprite_frames.has_animation(&"idle") else body.animation
	var texture := body.sprite_frames.get_frame_texture(animation, 0)
	if texture == null:
		return Rect2(0, 0, 1, 32)
	var drawn := Rect2(Vector2.ZERO, texture.get_size())
	var image := texture.get_image()
	if image != null and not image.is_empty():
		if image.is_compressed():
			image.decompress()
		drawn = Rect2(image.get_used_rect())
	var corner := body.offset - (texture.get_size() / 2.0 if body.centered else Vector2.ZERO)
	return Rect2(corner + drawn.position, drawn.size)
