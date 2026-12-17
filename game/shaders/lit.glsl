// Simple lit shader for the world: sun (lambert + wrap), hemisphere ambient and exponential fog
// that fades into the sky's horizon color. Fragment stage only; lovr supplies the vertex stage.
Constants {
  vec4 sunDir;      // xyz = direction towards sun
  vec4 sunColor;
  vec4 skyAmbient;  // ambient from above
  vec4 groundAmbient;
  vec4 fogColor;    // a = density
};

vec4 lovrmain() {
  vec4 base = DefaultColor;
  if (base.a < 0.35) discard;
  vec3 n = normalize(Normal);
  if (!FrontFacing) n = -n;
  float ndl = dot(n, normalize(sunDir.xyz));
  float wrap = max((ndl + 0.25) / 1.25, 0.0);
  vec3 ambient = mix(groundAmbient.rgb, skyAmbient.rgb, n.y * 0.5 + 0.5);
  vec3 lit = base.rgb * (ambient + sunColor.rgb * wrap);
  float d = length(PositionWorld - CameraPositionWorld);
  float fog = 1.0 - exp(-d * fogColor.a);
  return vec4(mix(lit, fogColor.rgb, clamp(fog, 0.0, 1.0)), 1.0);
}
