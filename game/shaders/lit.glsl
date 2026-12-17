// Simple lit shader for the world: sun (lambert + wrap), up to 8 point lights, hemisphere ambient
// and exponential fog that fades into the sky's horizon color. Fragment stage only; lovr supplies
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
};

vec4 lovrmain() {
  vec4 base = DefaultColor;
  if (base.a < 0.35) discard;
  vec3 n = normalize(Normal);
  if (!FrontFacing) n = -n;
  float ndl = dot(n, normalize(sunDir.xyz));
  float wrap = max((ndl + 0.25) / 1.25, 0.0);
  vec3 ambient = mix(groundAmbient.rgb, skyAmbient.rgb, n.y * 0.5 + 0.5);
  vec3 light = ambient + sunColor.rgb * wrap;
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
  vec3 lit = base.rgb * light;
  float d = length(PositionWorld - CameraPositionWorld);
  float fog = 1.0 - exp(-d * fogColor.a);
  return vec4(mix(lit, fogColor.rgb, clamp(fog, 0.0, 1.0)), 1.0);
}
