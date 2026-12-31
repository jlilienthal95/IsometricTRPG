// Cuts away the pixels a half-step tile's banks stand in front of (see
// Footing.gd). rim_center is the middle of the sunk surface, in world pixels.
uniform bool rim_on = false;
uniform bool rim_left = false;
uniform bool rim_right = false;
uniform bool rim_front = false;
uniform vec2 rim_center;

bool behind_rim(vec2 at) {
	if (!rim_on) {
		return false;
	}
	vec2 d = at - rim_center;
	float across = min(abs(d.x), 16.0);
	return (rim_front && d.y > across * 0.5)
		|| (rim_left && d.x <= 0.0 && d.y > -across * 0.5)
		|| (rim_right && d.x >= 0.0 && d.y > -across * 0.5);
}
