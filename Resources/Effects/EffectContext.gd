class_name EffectContext
extends RefCounted

var grid: BattleGrid
var mover: UnitMover
var round_number: int = 0
var executor: EffectExecutor
# the heading of whatever set this effect off (a Direction step), or NONE when
# it has none. Neutral on purpose: a cast along a line, a map vent and a debug
# command all just say "this happened heading NE". Only directional effects
# read it, in their on_applied hook (WINDY takes it as its gust direction).
var direction: Direction.Cardinal = Direction.Cardinal.NONE

static func create(grid: BattleGrid, mover: UnitMover, executor: EffectExecutor, round_number: int = 0) -> EffectContext:
	var context = EffectContext.new()
	context.grid = grid
	context.mover = mover
	context.executor = executor
	context.round_number = round_number
	return context
