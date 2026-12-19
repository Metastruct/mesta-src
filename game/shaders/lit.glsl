// Simple lit shader for the world: sun (lambert + wrap) with cascaded shadows (client/shadows.lua), up to
// 8 point lights, hemisphere ambient and exponential fog that fades into the sky's horizon color. Fragment stage only; lovr supplies
// the vertex stage. A placeholder until a proper PBR pipeline (see README roadmap: Filament/filamented).
Constants {
  vec4 sunDir;      // xyz = direction towards sun
  vec4 sunColor;
  vec4 skyAmbient;  // ambient from above
  vec4 groundAmbient;
  vec4 fogColor;    // a = density
  vec4 lightPos[8];   // xyz = world position, w = range in meters
  vec4 lightColor[8]; // rgb = color * intensity
  int lightCount;
  mat4 shadowMatrix0;  // world -> near cascade clip space (client/shadows.lua)
  mat4 shadowMatrix1;  // world -> far cascade
  vec4 shadowParams;   // x = on, y = 1 / shadow map size, z = shadow distance (m), w = debug tint
  vec4 shadowOffset;   // x, y = normal offset (m) for the near / far cascade
  vec4 clipPlane;      // fragments with dot(vec4(p, 1), clipPlane) < 0 are dropped (mirrors; 0,0,0,1 = keep all)
};

uniform texture2DArray shadowMap;
uniform sampler shadowSampler;

// 3x3 tent filter of hardware depth compares (1 2 1 / 2 4 2 / 1 2 1), like CS:GO's csm_common_pc_ps2b
float shadowTaps(vec2 uv, float layer, float ref) {
  float t = shadowParams.y;
  float sum = 0.0;
  for (int y = -1; y <= 1; y++) {
    for (int x = -1; x <= 1; x++) {
      float w = (x == 0 ? 2.0 : 1.0) * (y == 0 ? 2.0 : 1.0);
      sum += w * texture(sampler2DArrayShadow(shadowMap, shadowSampler), vec4(uv + vec2(x, y) * t, layer, ref));
    }
  }
  return sum / 16.0;
}

// is uv inside [0.02, 0.98]: a little margin so the filter never reads past the cascade's edge
bool inCascade(vec2 uv) { return all(greaterThan(uv, vec2(0.02))) && all(lessThan(uv, vec2(0.98))); }

vec4 cascadeTint = vec4(0.0); // r_shadow_debug: rgb overlay, a = amount

float sunShadow(vec3 n, float ndl) {
  if (shadowParams.x < 0.5 || ndl <= 0.0) return 1.0;
  float slope = 1.0 - ndl; // surfaces at a grazing angle to the light need more offset
  vec4 c0 = shadowMatrix0 * vec4(PositionWorld + n * shadowOffset.x * (0.5 + slope), 1.0);
  vec4 c1 = shadowMatrix1 * vec4(PositionWorld + n * shadowOffset.y * (0.5 + slope), 1.0);
  vec2 uv0 = c0.xy * 0.5 + 0.5;
  vec2 uv1 = c1.xy * 0.5 + 0.5;
  float s;
  if (inCascade(uv0)) {
    s = shadowTaps(uv0, 0.0, c0.z);
    // near the near cascade's edge blend into the far one, so there's no visible seam (CS:GO's split lerp)
    vec2 e = abs(uv0 - 0.5) * 2.0;
    float blend = smoothstep(0.8, 0.96, max(e.x, e.y));
    if (blend > 0.0 && inCascade(uv1)) s = mix(s, shadowTaps(uv1, 1.0, c1.z), blend);
    if (shadowParams.w > 0.5) cascadeTint = vec4(mix(vec3(0.1, 0.9, 0.1), vec3(0.1, 0.2, 1.0), blend), 0.4);
  } else if (inCascade(uv1)) {
    s = shadowTaps(uv1, 1.0, c1.z);
    if (shadowParams.w > 0.5) cascadeTint = vec4(0.1, 0.2, 1.0, 0.4);
  } else {
    return 1.0;
  }
  // fade out toward the shadow distance
  float d = length(PositionWorld.xz - CameraPositionWorld.xz);
  return mix(s, 1.0, smoothstep(shadowParams.z * 0.7, shadowParams.z * 0.95, d));
}

vec4 lovrmain() {
  if (dot(vec4(PositionWorld, 1.0), clipPlane) < 0.0) discard;
  vec4 base = DefaultColor;
  if (base.a < 0.35) discard;
  vec3 n = normalize(Normal);
  if (!FrontFacing) n = -n;
  float ndl = dot(n, normalize(sunDir.xyz));
  float wrap = max((ndl + 0.25) / 1.25, 0.0);
  vec3 ambient = mix(groundAmbient.rgb, skyAmbient.rgb, n.y * 0.5 + 0.5);
  vec3 light = ambient + sunColor.rgb * wrap * sunShadow(n, ndl);
  for (int i = 0; i < lightCount && i < 8; i++) {
    vec3 L = lightPos[i].xyz - PositionWorld;
    float d = length(L);
    float range = lightPos[i].w;
    // inverse square with a smooth window so the light ends exactly at its range
    float window = clamp(1.0 - pow(d / range, 4.0), 0.0, 1.0);
    float att = window * window / (1.0 + d * d);
    float lambert = max((dot(n, L / max(d, 1e-4)) + 0.15) / 1.15, 0.0);
    light += lightColor[i].rgb * lambert * att;
  }
  vec3 lit = mix(base.rgb * light, cascadeTint.rgb, cascadeTint.a);
  float d = length(PositionWorld - CameraPositionWorld);
  float fog = 1.0 - exp(-d * fogColor.a);
  return vec4(mix(lit, fogColor.rgb, clamp(fog, 0.0, 1.0)), 1.0);
}
