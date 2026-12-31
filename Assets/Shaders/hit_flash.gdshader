shader_type canvas_item;

// Actor sprite shader: a hit flash over the light reflected from the ground
// and a soft status tint. One shader, so they can't fight over the sprite.
//   glow_*   light coming up off the tile the actor occupies: strongest at the
//            feet, fading upward. Off entirely while a flash is showing
//   flash_*  the brief full-colour flash when the actor is hit (red)
//   tint_*   a gentle wash for an ongoing status (the electrified blue pulse);
//            animated by the actor, 0 = none
// COLOR arrives as the texture already multiplied by modulate (the parents'
// included), so fading the actor's VisualRoot (set_effect_alpha) reaches the
// sprite. Don't sample TEXTURE again on top: that squares every colour.
uniform float flash_amount: hint_range(0.0, 1.0) = 0.0;
uniform vec4 flash_color: source_color = vec4(1.0, 0.0, 0.0, 1.0);
uniform float tint_amount: hint_range(0.0, 1.0) = 0.0;
uniform vec4 tint_color: source_color = vec4(0.45, 0.72, 1.0, 1.0);

uniform float glow_amount: hint_range(0.0, 1.0) = 0.0;
uniform vec4 glow_color: source_color = vec4(1.0);
uniform float glow_feet_y = 0.0;	// sprite pixels: where the body meets the ground
uniform float glow_reach = 1.0;		// sprite pixels above that where it has faded out

// half steps: the part of the body below the water, and behind the banks
#include "res://Assets/Shaders/footing.gdshaderinc"
uniform bool wet = false;
uniform float waterline;	// world y of the water's surface
uniform vec4 water_color: source_color = vec4(0.24, 0.74, 0.78, 1.0);
uniform vec4 ripple_color: source_color = vec4(0.82, 0.98, 0.98, 1.0);

varying float local_y;
varying vec2 world_at;

void vertex() {
	local_y = VERTEX.y;
	world_at = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy;
}

void fragment() {
	vec4 original = COLOR;
	vec3 rgb = mix(original.rgb, tint_color.rgb, tint_amount);
	if (flash_amount > 0.0) {
		rgb = mix(rgb, flash_color.rgb, flash_amount);
	} else {
		float lift = 1.0 - smoothstep(0.0, glow_reach, glow_feet_y - local_y);
		// screen blend: brightens toward the colour without blowing out
		rgb = 1.0 - (1.0 - rgb) * (1.0 - glow_color.rgb * glow_amount * lift);
	}
	float alpha = original.a;
	if (wet) {
		float under = world_at.y - waterline;
		if (under > 0.0) {
			// legs fade out fast, so nothing points below the water's surface
			rgb = mix(rgb, water_color.rgb, 0.7);
			alpha *= 0.5 * clamp(1.0 - under / 4.0, 0.0, 1.0);
		} else if (under > -1.0 && alpha > 0.5) {
			rgb = ripple_color.rgb;
		}
	}
	if (behind_rim(world_at)) {
		alpha = 0.0;
	}
	COLOR = vec4(rgb, alpha);
}
