class_name ScriptCompileTests
extends TestSuite

# Every game script must compile, and every scene / resource must load.
#
# The other suites only load the scripts they happen to touch, so a broken file
# nothing tests (a deleted function a visual still calls, a typo in a rarely
# used handler) used to pass the whole run. This suite loads ALL of them, so a
# parse or compile error anywhere is a failure here, named by file.
#
# Skipped: addons (third-party), Tools (EditorScripts: they extend editor-only
# classes that don't exist at game runtime), and .godot (import cache).

const SKIP := ["res://addons", "res://Tools", "res://.godot"]

# Known-broken resources, listed (not silently skipped) so every run shows them.
# Anything broken that ISN'T listed here fails the suite.
const KNOWN_STALE := {
	"res://Assets/Sprites/Tilesets/isoTiles.tres": "old prototype map on a tileset whose texture was deleted (56d94ff); nothing uses it",
	"res://Assets/Sprites/Tilesets/isoTilesMid.tres": "old prototype map on a tileset whose texture was deleted (56d94ff); nothing uses it",
	"res://Scenes/Battle/Maps/testmap.tscn": "old prototype map on a tileset whose texture was deleted (56d94ff); nothing uses it",
	"res://Scenes/game.tscn": "old prototype map on a tileset whose texture was deleted (56d94ff); nothing uses it",
}

func _init() -> void:
	suite_name = "ScriptCompile"

func run() -> void:
	_test_scripts_compile()
	_test_resources_load()

func _test_scripts_compile() -> void:
	var paths := TestSuite.list_files("res://", [".gd"], SKIP)
	var broken: Array[String] = []
	for path in paths:
		var script := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE) as GDScript
		if script == null or not script.can_instantiate():
			broken.append(path)
	check(paths.size() > 50, "compile: found the project's scripts", "found %d" % paths.size())
	check(broken.is_empty(), "compile: all %d game scripts compile" % paths.size(), "broken: %s" % ", ".join(broken))

# a scene or resource with a missing or renamed dependency fails to load
func _test_resources_load() -> void:
	var paths := TestSuite.list_files("res://", [".tscn", ".tres"], SKIP)
	var broken: Array[String] = []
	for path in paths:
		if KNOWN_STALE.has(path):
			skip("load: " + path.get_file(), KNOWN_STALE[path])
			continue
		if ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REUSE) == null:
			broken.append(path)
	check(broken.is_empty(), "load: all %d scenes and resources load" % paths.size(), "broken: %s" % ", ".join(broken))
