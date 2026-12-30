class_name DebugExplainer
extends RefCounted

# Explains what a debug action did, and why, in plain lines for the debug
# panel: "BURNING went out at once on (3, 2, 0): GRASS can't sustain it
# (needs WOOD, DRY_GRASS)", "SOAKED neutralized BURNING", "+SLIPPERY on 2
# tiles", "terrain GRASS -> ICE", "Theo moved (1, 1, 0) -> (4, 1, 0)".
#
# begin() snapshots every tile and actor and starts recording removals (with
# their reasons, from EffectExecutor.effect_removed); finish() snapshots again
# and turns the difference into sentences. Reasons come from the same rules the
# effects use (EffectRules), so the explanation can't drift from the behaviour.

var _grid: BattleGrid
var _executor: EffectExecutor
var _before: Dictionary = {}
var _removals: Array[Dictionary] = []	# { key, effect_id, reason, terrain }

func begin(grid: BattleGrid, executor: EffectExecutor) -> void:
	_grid = grid
	_executor = executor
	_before = _snapshot()
	_removals.clear()
	if not executor.effect_removed.is_connected(_on_removed):
		executor.effect_removed.connect(_on_removed)

# action: { kind: "apply" | "remove" | "clear" | "tick" | "terrain" | "walkable",
#           effect_id (apply/remove), direction (apply), cells,
#           targets: what the action aimed at, as key_of() keys (default: cells) }
func finish(action: Dictionary) -> Array[String]:
	if _executor != null and _executor.effect_removed.is_connected(_on_removed):
		_executor.effect_removed.disconnect(_on_removed)
	var after := _snapshot()
	var lines: Array[String] = []
	var explained := {}		# "key|effect" already covered by the action's own lines
	if action.get("kind") == "apply":
		lines.append_array(_explain_apply(action, after, explained))
	elif action.get("kind") in ["remove", "clear"]:
		lines.append_array(_explain_removal_request(action, after, explained))
	lines.append_array(_explain_side_effects(action, after, explained))
	if lines.is_empty():
		lines.append("no change")
	return lines

# --- snapshots ------------------------------------------------------------------

func _snapshot() -> Dictionary:
	var snap := {}
	var seen_actors := {}
	for cell in _grid.get_all_cells():
		var tile := _grid.get_tile(cell)
		snap[cell] = {
			"kind": "tile",
			"terrain": tile.terrain_type,
			"walkable": tile.is_walkable,
			"effects": _effects_of(tile.active_effects),
		}
		for actor in [tile.unit_ref, tile.object_ref]:
			if actor != null and is_instance_valid(actor) and not seen_actors.has(actor.get_instance_id()):
				seen_actors[actor.get_instance_id()] = true
				snap[_actor_key(actor)] = {
					"kind": "actor",
					"name": _actor_name(actor),
					"cell": actor.grid_position,
					"effects": _effects_of(actor.data.active_effects),
					"immune": actor.data.immunities.duplicate(),
					"dead": actor.data.is_dead,
				}
	return snap

func _effects_of(instances: Array) -> Dictionary:
	var out := {}
	for inst in instances:
		out[inst.effect_id] = {"direction": inst.direction, "rounds": inst.rounds_remaining}
	return out

# the key a target is tracked under: its cell for a tile, an id for an actor
static func key_of(target) -> Variant:
	return target.cell if target is BattleTileData else _actor_key(target)

func _targets_of(action: Dictionary) -> Array:
	return action.get("targets", action.get("cells", []))

func _on_removed(target, effect_id: EffectId.Id, reason) -> void:
	var key = key_of(target)
	_removals.append({
		"key": key,
		"effect_id": effect_id,
		"reason": reason,
		"terrain": target.terrain_type if target is BattleTileData else -1,
	})

func _removal_of(key, effect_id: EffectId.Id) -> Dictionary:
	for r in _removals:
		if r["key"] == key and r["effect_id"] == effect_id:
			return r
	return {}

# --- the action's own effect ----------------------------------------------------

func _explain_apply(action: Dictionary, after: Dictionary, explained: Dictionary) -> Array[String]:
	var effect_id: EffectId.Id = action["effect_id"]
	var direction: Direction.Cardinal = action.get("direction", Direction.NONE)
	var name := _name(effect_id)
	var groups := _Groups.new()
	for key in _targets_of(action):
		if not after.has(key) or not _before.has(key):
			continue
		var place = _where(key, after[key])
		explained["%s|%d" % [key, effect_id]] = true
		var had: bool = _before[key]["effects"].has(effect_id)
		var now: Dictionary = after[key]["effects"].get(effect_id, {})
		if now.is_empty():
			var why := _why_it_did_not_stick(key, effect_id, after)
			groups.add(why[0], place, why[1])
		elif had:
			groups.add("%s refreshed" % name, place)
		else:
			var line := "%s applied" % name
			if direction != Direction.NONE:
				if now["direction"] == Direction.NONE:
					line += " (it has no heading: %s ignored)" % Direction.name_of(direction)
				else:
					line += ", heading %s" % Direction.name_of(now["direction"])
			groups.add(line, place)
	return groups.lines()

# the applied effect is gone again: say what took it. Returns [what, why], so
# the place can sit between them: "BURNING went out at once on 2 tiles: ..."
func _why_it_did_not_stick(key, effect_id: EffectId.Id, after: Dictionary) -> Array[String]:
	var name := _name(effect_id)
	var was: Dictionary = _before[key]
	var removal := _removal_of(key, effect_id)
	if removal.get("reason") == EffectExecutor.RemovalReason.NEUTRALIZED:
		var by := _neutralizer_on(after[key]["effects"], effect_id)
		return ["%s was cancelled at once" % name, (" by %s already there" % _name(by)) if by != EffectId.Id.NONE else ""]
	if was["kind"] == "actor":
		if was["immune"].has(effect_id):
			return ["%s had no effect" % name, ": immune to it"]
		if was["dead"]:
			return ["%s had no effect" % name, ": down"]
		return ["%s didn't take" % name, ""]
	var terrain: int = removal.get("terrain", was["terrain"])
	var needs: Array = EffectRules.SUSCEPTIBLE_TERRAIN.get(effect_id, [])
	if not needs.is_empty() and not needs.has(terrain):
		return ["%s went out at once" % name, ": %s can't sustain it (needs %s)" % [_terrain(terrain), ", ".join(needs.map(_terrain))]]
	if removal.is_empty():
		return ["%s didn't take" % name, ""]
	return ["%s was removed by its own handler as it landed" % name, ""]

# an effect on the target that cancels `effect_id`, in either direction of the
# neutralize rules (it neutralizes us, or we'd neutralize it)
func _neutralizer_on(effects: Dictionary, effect_id: EffectId.Id) -> EffectId.Id:
	for other in effects:
		if EffectRules.NEUTRALIZE_MAP.get(other, []).has(effect_id) or EffectRules.NEUTRALIZE_MAP.get(effect_id, []).has(other):
			return other
	return EffectId.Id.NONE

func _explain_removal_request(action: Dictionary, after: Dictionary, explained: Dictionary) -> Array[String]:
	var places := {}	# effect -> where it came off
	var wanted = action.get("effect_id", EffectId.Id.NONE)
	for key in _targets_of(action):
		if not after.has(key) or not _before.has(key):
			continue
		for effect_id in _before[key]["effects"]:
			if action["kind"] == "remove" and effect_id != wanted:
				continue
			if not after[key]["effects"].has(effect_id):
				if not places.has(effect_id):
					places[effect_id] = []
				places[effect_id].append(_where(key, after[key]))
				explained["%s|%d" % [key, effect_id]] = true
	var lines: Array[String] = []
	for effect_id in places:
		lines.append("removed %s from %s" % [_name(effect_id), _places_text(places[effect_id])])
	if lines.is_empty() and action["kind"] == "remove":
		lines.append("%s wasn't on any target" % _name(wanted))
	return lines

# --- everything else that changed -----------------------------------------------

func _explain_side_effects(action: Dictionary, after: Dictionary, explained: Dictionary) -> Array[String]:
	var lost := _Groups.new()
	var gained := _Groups.new()
	var other := _Groups.new()
	var cause := (" (set off by %s)" % _name(action["effect_id"])) if action.get("kind") == "apply" else ""
	for key in after:
		var now: Dictionary = after[key]
		var was: Dictionary = _before.get(key, {})
		var where = _where(key, now)	# a cell or an actor name
		if was.is_empty():
			continue
		for effect_id in was["effects"]:
			if not now["effects"].has(effect_id) and not explained.has("%s|%d" % [key, effect_id]):
				lost.add(_why_removed(key, effect_id, was, action), where)
		for effect_id in now["effects"]:
			if not was["effects"].has(effect_id) and not explained.has("%s|%d" % [key, effect_id]):
				gained.add("+" + _name(effect_id), where, cause)
		if now["kind"] == "tile":
			if now["terrain"] != was["terrain"]:
				other.add("terrain %s -> %s" % [_terrain(was["terrain"]), _terrain(now["terrain"])], where)
			if now["walkable"] != was["walkable"]:
				other.add("now %s" % ("walkable" if now["walkable"] else "blocked"), where)
		elif now["cell"] != was["cell"]:
			other.add("%s moved %s -> %s" % [now["name"], _cell(was["cell"]), _cell(now["cell"])], "")
	var lines: Array[String] = []
	lines.append_array(lost.lines())
	lines.append_array(gained.lines())
	lines.append_array(other.lines())
	return lines

func _why_removed(key, effect_id: EffectId.Id, was: Dictionary, action: Dictionary) -> String:
	var name := _name(effect_id)
	var removal := _removal_of(key, effect_id)
	if removal.get("reason") == EffectExecutor.RemovalReason.NEUTRALIZED:
		if action.get("kind") == "apply" and EffectRules.NEUTRALIZE_MAP.get(action["effect_id"], []).has(effect_id):
			return "%s neutralized %s" % [_name(action["effect_id"]), name]
		return "%s was neutralized" % name
	if was["kind"] == "tile":
		var terrain: int = removal.get("terrain", was["terrain"])
		var needs: Array = EffectRules.SUSCEPTIBLE_TERRAIN.get(effect_id, [])
		if not needs.is_empty() and not needs.has(terrain):
			return "%s went out: %s can't sustain it" % [name, _terrain(terrain)]
	if action.get("kind") == "tick" and was["effects"][effect_id]["rounds"] == 1:
		return "%s ran out" % name
	return "%s ended" % name

# --- formatting -----------------------------------------------------------------

# identical sentences about different places become one: "... on 3 tiles"
class _Groups:
	var _order: Array[String] = []
	var _places: Dictionary = {}
	var _suffix: Dictionary = {}
	# suffix goes after the place: "+SLIPPERY on 2 tiles (set off by FROZEN)"
	func add(text: String, place: Variant, suffix: String = "") -> void:
		if not _places.has(text):
			_order.append(text)
			_places[text] = []
			_suffix[text] = suffix
		if place != null and str(place) != "":
			_places[text].append(place)
	func lines() -> Array[String]:
		var out: Array[String] = []
		for text in _order:
			var places: Array = _places[text]
			var line := text if places.is_empty() else "%s on %s" % [text, DebugExplainer._places_text(places)]
			out.append(line + _suffix[text])
		return out

func _where(key, entry: Dictionary):
	return key if entry["kind"] == "tile" else entry["name"]

static func _actor_key(actor) -> String:
	return "actor:%d" % actor.get_instance_id()

func _actor_name(actor) -> String:
	var data = actor.data
	if data is UnitData:
		return data.name
	if data is BattleObjectData:
		return data.object_name
	return str(actor.name)

func _name(effect_id) -> String:
	return EffectId.Id.keys()[effect_id]

func _terrain(terrain) -> String:
	return BattleTileData.TerrainType.keys()[terrain] if terrain >= 0 else "?"

func _cell(cell: Vector3i) -> String:
	return "(%d, %d, %d)" % [cell.x, cell.y, cell.z]

# one place by name ("(3, 2, 0)", "Theo"); several as "3 tiles", "2 units" or,
# mixed, "3 tiles and Theo"
static func _places_text(places: Array) -> String:
	if places.size() == 1:
		return str(places[0])
	var tiles := places.filter(func(p): return p is Vector3i)
	var actors := places.filter(func(p): return not p is Vector3i)
	var parts: Array[String] = []
	if tiles.size() == 1:
		parts.append(str(tiles[0]))
	elif tiles.size() > 1:
		parts.append("%d tiles" % tiles.size())
	if actors.size() == 1:
		parts.append(str(actors[0]))
	elif actors.size() > 1:
		parts.append("%d units" % actors.size())
	return " and ".join(parts)
