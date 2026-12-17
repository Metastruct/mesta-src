// Prepended to every sky shader. Normal = view ray, Time = seconds.
Constants { vec4 sunDir; vec4 params; };

float hash12(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * .1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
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
  float tw = 0.6 + 0.4 * sin(Time * (2.0 + h * 40.0) + h * 100.0);
  return smoothstep(0.25, 0.0, r) * tw;
}
// clouds on a plane above the camera
float clouds(vec3 d, float scale, float cover, float speed) {
  if (d.y <= 0.01) return 0.0;
  vec2 uv = d.xz / d.y * scale;
  float n = fbm(vec3(uv + Time * speed, Time * 0.01));
  return smoothstep(cover, cover + 0.25, n) * smoothstep(0.0, 0.15, d.y);
}
