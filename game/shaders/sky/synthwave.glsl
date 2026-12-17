vec4 lovrmain() {
  vec3 d = normalize(Normal);
  vec3 s = normalize(sunDir.xyz);
  float h = d.y;
  vec3 col = mix(vec3(0.95, 0.35, 0.55), vec3(0.08, 0.02, 0.20), smoothstep(-0.02, 0.5, h));
  // striped sun
  float sd = dot(d, s);
  float sun = smoothstep(0.985, 0.987, sd);
  float stripe = step(0.5, fract((d.y - s.y) * 90.0 + Time * 0.5)) + step(0.0, d.y - s.y + 0.005);
  col = mix(col, mix(vec3(1.0, 0.2, 0.5), vec3(1.0, 0.9, 0.2), smoothstep(-0.12, 0.12, d.y - s.y + 0.06)), sun * clamp(stripe, 0.0, 1.0));
  col += vec3(1.0, 0.3, 0.6) * pow(max(sd, 0.0), 30.0) * 0.4;
  // grid below the horizon
  if (h < 0.0) {
    vec2 uv = d.xz / -h;
    vec2 g = abs(fract(uv * 2.0 + vec2(0.0, Time * 0.5)) - 0.5);
    float line = smoothstep(0.05, 0.0, min(g.x, g.y) * (-h) * 8.0);
    col = mix(vec3(0.05, 0.0, 0.1), vec3(0.2, 0.9, 1.0), line * smoothstep(-0.6, -0.01, h));
  }
  col += stars(d, 0.03) * smoothstep(0.1, 0.5, h);
  return vec4(col, 1.0);
}
