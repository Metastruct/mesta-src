// Fragment stage for maps from a file, after lit.glsl's constants and sunShadow() (client/bigmap.lua puts them in front
// of this). A flat colour with a made-up pattern, the lamps' and the sky's light from the file, the sun on top. The
// patterns and the light are those of the Godot version (mesta/shaders/map_common.gdshaderinc).
#ifdef SHEET
uniform texture2D lightSheet;
layout(location = 0) in vec2 sheetUV;
#else
layout(location = 0) in vec4 cornerLight;
#endif
layout(location = 1) in vec3 tint;
layout(location = 2) flat in float kind;
layout(location = 3) in vec3 spot;
layout(location = 4) in vec3 facing;

float hash(vec2 p) {
  vec3 q = fract(vec3(p.xyx) * 0.1031);
  q += dot(q, q.yzx + 33.33);
  return fract((q.x + q.y) * q.z);
}
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
// w: metres in a pixel. Everything fades out before it gets smaller than one
float grain(vec2 p, float w) { return w > 0.75 ? 0.0 : (noise(p) - 0.5) * clamp(1.5 - w * 2.0, 0.0, 1.0); }
float joint(vec2 p, vec2 wide, vec2 w) {
  vec2 a = 0.5 - abs(fract(p) - 0.5);
  vec2 j = 1.0 - smoothstep(wide * 0.5, wide * 0.5 + w, a);
  return max(j.x, j.y) * clamp(1.0 - max(w.x, w.y) * 2.0, 0.0, 1.0);
}
float cell(vec2 p, float w) { return w > 0.5 ? 0.0 : (hash(floor(p)) - 0.5) * (1.0 - w * 2.0); }
float pattern(int k, vec2 p, float w) {
  if (w > 0.6) return 1.0;
  if (k == 1) { // brick
    vec2 q = p / vec2(0.24, 0.08);
    q.x += 0.5 * mod(floor(q.y), 2.0);
    return 1.0 + 0.3 * cell(q, w / 0.08) - 0.35 * joint(q, vec2(0.05, 0.14), vec2(w / 0.24, w / 0.08));
  }
  if (k == 2) return 1.0 + 0.12 * cell(p / 0.3, w / 0.3) - 0.3 * joint(p / 0.3, vec2(0.03), vec2(w / 0.3)); // tile
  if (k == 3) { // wood: boards 15 cm wide
    vec2 q = vec2(p.x / 0.15, p.y / 2.4);
    q.y += hash(vec2(floor(q.x), 7.0));
    return 1.0 + 0.2 * cell(q, w / 0.15) + 0.25 * grain(vec2(p.x * 60.0, p.y * 3.0), w * 60.0) - 0.35 * joint(q, vec2(0.05, 0.004), vec2(w / 0.15, w / 2.4));
  }
  if (k == 4) return 1.0 + 0.08 * cell(p, w) + 0.1 * grain(vec2(p.x * 3.0, p.y * 90.0), w * 90.0) - 0.3 * joint(p, vec2(0.015), vec2(w)); // metal sheets
  if (k == 5) return 1.0 + 0.3 * grain(p * 1.3, w * 1.3) + 0.3 * grain(p * 9.0, w * 9.0); // ground
  if (k == 6) return 1.0 + 0.16 * grain(p * 0.9, w * 0.9) + 0.12 * grain(p * 25.0, w * 25.0) - 0.2 * joint(p / 2.0, vec2(0.008), vec2(w / 2.0)); // concrete
  if (k == 7) return 1.0 + 0.14 * grain(p * 80.0, w * 80.0) + 0.06 * grain(p * 2.0, w * 2.0); // plaster, carpet
  return 1.0 + 0.1 * grain(p * 6.0, w * 6.0);
}

// bright places roll off instead of being cut at white; up to a half it changes nothing
vec3 soft(vec3 c) {
  vec3 o = max(c - 0.5, vec3(0.0));
  return min(c, vec3(0.5)) + o / (1.0 + o * 1.6);
}

vec4 lovrmain() {
  if (dot(vec4(PositionWorld, 1.0), clipPlane) < 0.0) discard;
#ifdef SHEET
  vec4 l = texture(sampler2D(lightSheet, Sampler), sheetUV);
#else
  vec4 l = cornerLight;
#endif
  vec3 sky = mix(skyAmbient.rgb, groundAmbient.rgb, 0.3) * mapParams.y;
  vec3 light = l.rgb * l.rgb * mapParams.x + sky * l.a + vec3(0.04);
  vec3 n = normalize(Normal);
  vec3 c = tint * tint;
  float d = length(PositionWorld - CameraPositionWorld);
  float fog = clamp(1.0 - exp(-d * fogColor.a), 0.0, 1.0);
#ifdef GLASS
  vec3 v = (CameraPositionWorld - PositionWorld) / max(d, 1e-4);
  float a = kind / 255.0;
  if (mapParams.w > 0.5) { // water: small waves
    vec2 p = PositionWorld.xz;
    float t = Time;
    n = normalize(n + vec3(noise(p * 1.7 + t * 0.35) - 0.5, 0.0, noise(p * 1.7 - t * 0.3 + 17.0) - 0.5) * 0.35);
  }
  float graze = pow(1.0 - min(abs(dot(n, v)), 1.0), 3.0);
  vec3 seen = c * light + light * graze * 0.15;
  return vec4(mix(soft(seen), fogColor.rgb, fog), mix(a, 0.95, graze * 0.5));
#else
  vec2 p = facing.y > 0.6 ? spot.xz : facing.x > facing.z ? spot.zy : spot.xy;
  vec2 w = fwidth(p); // before the lift: at its edge the pattern jumps
  // the lifts are rooms that are all alike, and a ride changes one for another: in the one near the camera the pattern
  // counts from its middle, so nothing moves on the walls when we get somewhere else (client/bigmap.lua)
  if (all(lessThan(abs(spot - liftAt.xyz), liftHalf.xyz)))
    p -= facing.y > 0.6 ? liftAt.xz : facing.x > facing.z ? liftAt.zy : liftAt.xy;
  int k = int(kind + 0.5) >> 4;
  if (k >= 8) return vec4(mix(soft(c * 1.2), fogColor.rgb, fog), 1.0); // a lamp's glass, a screen
  c *= max(pattern(k, p, max(w.x, w.y)), 0.0);
  float ndl = dot(n, sunDir.xyz);
  float open = smoothstep(0.0, 0.06, l.a); // the sun does not come in where no sky is seen
  if (ndl > 0.0 && open > 0.0) {
    // farther than the shadows reach, the sky that is seen says how much sun there may be
    float far = shadowParams.x < 0.5 ? 1.0 : smoothstep(shadowParams.z * 0.7, shadowParams.z * 0.95, length(PositionWorld.xz - CameraPositionWorld.xz));
    light += sunColor.rgb * mapParams.z * ndl * open * sunShadow(n, ndl) * mix(1.0, smoothstep(0.15, 0.5, l.a), far);
  }
  for (int i = 0; i < lightCount && i < 8; i++) { // lights that are not the map's own
    vec3 L = lightPos[i].xyz - PositionWorld;
    float r = length(L);
    float window = clamp(1.0 - pow(r / lightPos[i].w, 4.0), 0.0, 1.0);
    light += lightColor[i].rgb * max(dot(n, L / max(r, 1e-4)), 0.0) * window * window / (1.0 + r * r);
  }
  return vec4(mix(soft(c * light), fogColor.rgb, fog), 1.0);
#endif
}
