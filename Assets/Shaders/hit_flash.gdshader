shader_type canvas_item;

// Actor sprite shader: a hit flash over a soft status tint.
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

void fragment() {
	vec4 original = COLOR;
	vec3 rgb = mix(original.rgb, tint_color.rgb, tint_amount);
	rgb = mix(rgb, flash_color.rgb, flash_amount);
	COLOR = vec4(rgb, original.a);
}
