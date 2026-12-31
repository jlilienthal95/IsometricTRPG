shader_type canvas_item;

// Recolors a highlight sprite to a solid tint, using only the source texture's
// alpha as a shape mask. Needed because the highlight art is blue and plain
// modulate (a multiply) can't tint it toward colors the texture lacks — a
// route drawn over the blue range highlight would stay blue-on-blue.
uniform vec4 tint : source_color = vec4(1.0);

#include "res://Assets/Shaders/footing.gdshaderinc"

// a light rim round each tile, so neighbouring highlights read as separate
uniform float edge_light : hint_range(0.0, 1.0) = 0.55;

varying vec2 world_at;

float shape_at(sampler2D art, vec2 uv) {
	if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
		return 0.0;
	}
	return texture(art, uv).a;
}

void vertex() {
	world_at = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	float mask = behind_rim(world_at) ? 0.0 : texture(TEXTURE, UV).a;
	// on the rim if the art ends within a pixel above, below or two to a side
	// (two across to one down is how the diamond's sides step)
	vec2 px = TEXTURE_PIXEL_SIZE;
	float inside = min(
		min(shape_at(TEXTURE, UV + vec2(px.x * 2.0, 0.0)), shape_at(TEXTURE, UV - vec2(px.x * 2.0, 0.0))),
		min(shape_at(TEXTURE, UV + vec2(0.0, px.y)), shape_at(TEXTURE, UV - vec2(0.0, px.y))));
	float rim = step(inside, 0.05);
	COLOR = vec4(mix(tint.rgb, vec3(1.0), rim * edge_light), mask * mix(tint.a, 1.0, rim));
}
