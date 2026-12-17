vec4 lovrmain() {
  vec3 d = normalize(Normal);
  vec3 s = normalize(sunDir.xyz);
  float h = max(d.y, -0.2);
  vec3 col = mix(vec3(0.75, 0.85, 0.95), vec3(0.22, 0.45, 0.85), pow(max(h, 0.0), 0.5));
  col = mix(col, vec3(0.55, 0.55, 0.5), smoothstep(0.0, -0.2, d.y));
  float sd = max(dot(d, s), 0.0);
  col += vec3(1.0, 0.95, 0.8) * (pow(sd, 1000.0) * 6.0 + pow(sd, 12.0) * 0.25);
  float c = clouds(d, 0.8, 0.5, 0.015);
  col = mix(col, vec3(1.0) * (0.85 + 0.15 * sd), c * 0.9);
  return vec4(col, 1.0);
}
