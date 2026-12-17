vec4 lovrmain() {
  vec3 d = normalize(Normal);
  vec3 m = normalize(sunDir.xyz); // the "sun" is the moon
  float h = d.y;
  vec3 col = mix(vec3(0.03, 0.05, 0.10), vec3(0.005, 0.01, 0.03), smoothstep(0.0, 0.6, h));
  col += stars(d, 0.06) * smoothstep(-0.05, 0.2, h);
  // milky way band
  float band = exp(-pow(dot(d, normalize(vec3(0.3, 0.2, 1.0))) * 4.0, 2.0));
  col += vec3(0.25, 0.22, 0.35) * band * fbm(d * 6.0) * 0.6;
  float md = max(dot(d, m), 0.0);
  col += vec3(0.9, 0.95, 1.0) * smoothstep(0.9995, 0.9997, md) + vec3(0.2, 0.25, 0.35) * pow(md, 60.0);
  return vec4(col, 1.0);
}
