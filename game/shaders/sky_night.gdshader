// Port of mesta's game/shaders/sky/night.glsl (+ common.glsl helpers) to a Godot sky shader.
shader_type sky;

uniform vec3 sun_dir = vec3(0.3, 0.5, -0.6); // the "sun" is the moon

float hash13(vec3 p3) { p3 = fract(p3 * .1031); p3 += dot(p3, p3.zyx + 31.32); return fract((p3.x + p3.y) * p3.z); }
float noise3(vec3 x) {
	vec3 i = floor(x); vec3 f = fract(x); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash13(i + vec3(0,0,0)), hash13(i + vec3(1,0,0)), f.x), mix(hash13(i + vec3(0,1,0)), hash13(i + vec3(1,1,0)), f.x), f.y),
	           mix(mix(hash13(i + vec3(0,0,1)), hash13(i + vec3(1,0,1)), f.x), mix(hash13(i + vec3(0,1,1)), hash13(i + vec3(1,1,1)), f.x), f.y), f.z);
}
float fbm(vec3 p) { float a = 0.5, s = 0.0; for (int i = 0; i < 5; i++) { s += a * noise3(p); p *= 2.03; a *= 0.5; } return s; }
float stars(vec3 d, float density) {
	vec3 p = d * 300.0; vec3 c = floor(p); float h = hash13(c);
	if (h > density) return 0.0;
	vec3 f = fract(p) - 0.5; float r = length(f);
	float tw = 0.6 + 0.4 * sin(TIME * (2.0 + h * 40.0) + h * 100.0);
	return smoothstep(0.25, 0.0, r) * tw;
}

void sky() {
	vec3 d = normalize(EYEDIR);
	vec3 m = normalize(sun_dir);
	float h = d.y;
	vec3 col = mix(vec3(0.03, 0.05, 0.10), vec3(0.005, 0.01, 0.03), smoothstep(0.0, 0.6, h));
	if (!AT_CUBEMAP_PASS) {
		col += stars(d, 0.06) * smoothstep(-0.05, 0.2, h);
	}
	float band = exp(-pow(dot(d, normalize(vec3(0.3, 0.2, 1.0))) * 4.0, 2.0));
	col += vec3(0.25, 0.22, 0.35) * band * fbm(d * 6.0) * 0.6;
	float md = max(dot(d, m), 0.0);
	col += vec3(0.9, 0.95, 1.0) * smoothstep(0.9995, 0.9997, md) + vec3(0.2, 0.25, 0.35) * pow(md, 60.0);
	COLOR = col;
}
