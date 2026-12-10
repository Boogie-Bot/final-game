shader_type canvas_item;
// Ragged green infection border that creeps inward with `intensity` (0..1):
// a noisy blotchy edge, droplet spatter just inside it, and crack lines that
// reach further toward the centre as infection rises. Fully clear at 0.

uniform float intensity : hint_range(0.0, 1.0) = 0.0;
uniform vec4 tint : source_color = vec4(0.30, 0.62, 0.12, 1.0);
const float MAX_OPACITY = 0.5;

uniform vec4 dark : source_color = vec4(0.06, 0.22, 0.04, 1.0);

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

vec2 hash2(vec2 p) {
	return fract(sin(vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)))) * 43758.5453);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
			mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 5; i++) {
		v += a * vnoise(p);
		p = p * 2.03 + vec2(17.1, 9.2);
		a *= 0.5;
	}
	return v;
}

// x = distance to nearest cell point, y = distance to the border between
// cells (small on crack lines), z = random id of the nearest cell.
vec3 voronoi(vec2 p) {
	vec2 n = floor(p);
	vec2 f = fract(p);
	vec2 mg;
	vec2 mr;
	float md = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 r = g + hash2(n + g) - f;
			float d = dot(r, r);
			if (d < md) {
				md = d;
				mr = r;
				mg = g;
			}
		}
	}
	float border = 8.0;
	for (int j = -2; j <= 2; j++) {
		for (int i = -2; i <= 2; i++) {
			vec2 g = mg + vec2(float(i), float(j));
			vec2 r = g + hash2(n + g) - f;
			if (dot(mr - r, mr - r) > 0.00001) {
				border = min(border, dot(0.5 * (mr + r), normalize(r - mr)));
			}
		}
	}
	return vec3(sqrt(md), border, hash(n + mg));
}

void fragment() {
	float aspect = SCREEN_PIXEL_SIZE.y / SCREEN_PIXEL_SIZE.x;  // width / height
	vec2 p = UV * vec2(aspect, 1.0);

	// distance to the nearest screen edge as a fraction of that dimension
	// (0.25 = a quarter of the width or height in), corners rounded outward so
	// they fill in first
	vec2 e = min(UV, 1.0 - UV);
	float k = 30.0;
	float edge = -log(exp(-e.x * k) + exp(-e.y * k)) / k;

	float t = TIME * 0.015;
	float big = fbm(p * 2.6 + vec2(t, -t));
	float fine = fbm(p * 11.0 + 3.7);
	float rough = big * 0.65 + fine * 0.35;

	// how far in the main stain reaches
	float reach = 0.02 + intensity * 0.14;  // the ramp is applied by the script
	float field = edge + (rough - 0.5) * 0.14 - reach;

	// main blotchy border
	float mask = 1.0 - smoothstep(-0.012, 0.012, field);
	float depth = clamp(-field / 0.09, 0.0, 1.0);
	float a_main = mask * mix(0.40, 0.88, depth) * mix(0.25, 1.0, intensity);
	vec3 col = mix(tint.rgb, dark.rgb, clamp(fine * 0.7 + depth * 0.35, 0.0, 1.0));

	// droplet spatter in a band just inside the stain
	vec2 dp = p * 13.0;
	vec3 dv = voronoi(dp);
	float r = mix(0.10, 0.32, hash(floor(dp) + 4.1));
	float drop = 1.0 - smoothstep(r * 0.75, r, dv.x);
	drop *= step(0.72, dv.z);
	drop *= 1.0 - smoothstep(0.0, 0.03 + 0.04 * intensity, field);
	drop *= 1.0 - mask;
	float a_drop = drop * 0.75 * mix(0.25, 1.0, intensity);

	// crack lines: warped cell borders that reach further in with infection
	vec2 cp = p * 4.5 + (vec2(fbm(p * 5.0), fbm(p * 5.0 + 11.0)) - 0.5) * 0.9;
	vec3 cv = voronoi(cp);
	float width = 0.018 + 0.03 * fine;
	float crack = 1.0 - smoothstep(width * 0.4, width, cv.y);
	crack *= step(0.35, cv.z);  // skip some cells so cracks look broken, not a grid
	float crack_reach = 0.02 + 0.07 * intensity;
	crack *= 1.0 - smoothstep(0.0, crack_reach, field);
	crack *= smoothstep(0.08, 0.3, intensity);
	float a_crack = crack * 0.85;

	float a = max(a_main, max(a_drop, a_crack));
	col = mix(col, dark.rgb * 0.7, clamp(a_crack * (1.0 - mask * 0.5), 0.0, 1.0));
	col = mix(col, tint.rgb * 0.85, a_drop * (1.0 - mask));

	// never past a quarter of the screen in from any edge
	a *= 1.0 - smoothstep(0.20, 0.25, edge);
	// half strength at most
	a *= MAX_OPACITY;
	// nothing at all with no infection
	a *= smoothstep(0.0, 0.04, intensity);
	COLOR = vec4(col, a);
}
