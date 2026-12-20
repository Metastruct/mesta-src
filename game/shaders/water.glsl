// The lake's surface. Flat geometry (a thin cylinder from client/view.lua); the waves live here:
// four travelling sine waves give a perturbed normal for lighting, plus fresnel and a sun glint.
// Fragment stage only (lovr supplies the vertex stage, 'unlit' preset). Constants are sent per
// frame from view.drawWater; Time is a lovr built-in (seconds).
Constants {
  vec4 waterColor;    // rgb = deep-water tint, a = opacity
  vec4 sunDir;        // xyz = direction towards the sun
  vec4 sunColor;
  vec4 skyAmbient;
  vec4 groundAmbient;
  vec4 fogColor;      // a = density
  vec4 waveParams;    // x = wavelength scale, y = time scale, z = wave steepness, w = glint strength
};

// four travelling sine waves over the surface; their gradient is the normal
float waveH(vec2 p, float t) {
  float h = 0.0;
  h += sin(p.x * 0.55 + t * 1.3) * 0.6;
  h += sin(p.y * 0.75 - t * 0.9) * 0.5;
  h += sin((p.x + p.y) * 0.35 + t * 0.7) * 0.8;
  h += sin((p.x - p.y) * 1.10 - t * 1.9) * 0.3;
  return h;
}

vec4 lovrmain() {
  vec2 p = PositionWorld.xz * waveParams.x;
  float t = Time * waveParams.y;
  float e = 0.35;
  float h = waveH(p, t);
  float hx = waveH(p + vec2(e, 0.0), t);
  float hz = waveH(p + vec2(0.0, e), t);
  vec3 n = normalize(vec3((h - hx) * waveParams.z, 1.0, (h - hz) * waveParams.z));

  vec3 v = normalize(CameraPositionWorld - PositionWorld);
  float ndl = max(dot(n, sunDir.xyz), 0.0);
  vec3 ambient = mix(groundAmbient.rgb, skyAmbient.rgb, 0.6);
  vec3 col = waterColor.rgb * (ambient * 1.6 + sunColor.rgb * ndl * 0.7);

  // fresnel: grazing angles turn mirror-like (sky colour), looking straight down shows the deep tint
  float fres = pow(1.0 - max(dot(n, v), 0.0), 4.0);
  col = mix(col, skyAmbient.rgb * 2.0 + sunColor.rgb * 0.25, fres * 0.65);

  // sun glint
  vec3 r = reflect(-sunDir.xyz, n);
  col += sunColor.rgb * pow(max(dot(r, v), 0.0), 90.0) * waveParams.w;

  // fog like the world shader (lit.glsl)
  float d = length(PositionWorld - CameraPositionWorld);
  float fog = 1.0 - exp(-d * fogColor.a);
  col = mix(col, fogColor.rgb, clamp(fog, 0.0, 1.0));
  return vec4(col, waterColor.a);
}
