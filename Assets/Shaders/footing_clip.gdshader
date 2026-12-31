shader_type canvas_item;

// for flat sprites with no look of their own (a unit's shadow) on a sunk tile
#include "res://Assets/Shaders/footing.gdshaderinc"

varying vec2 world_at;

void vertex() {
	world_at = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	if (behind_rim(world_at)) {
		COLOR.a = 0.0;
	}
}
