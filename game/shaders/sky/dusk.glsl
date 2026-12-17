vec4 lovrmain() {
  vec3 d = normalize(Normal);
  vec3 s = normalize(sunDir.xyz);
  float h = d.y;
  vec3 top = vec3(0.10, 0.12, 0.30), mid = vec3(0.85, 0.42, 0.35), hor = vec3(1.0, 0.62, 0.30);
  vec3 col = mix(hor, mid, smoothstep(0.0, 0.18, h));
  col = mix(col, top, smoothstep(0.15, 0.7, h));
  col = mix(col, vec3(0.25, 0.18, 0.22), smoothstep(0.0, -0.3, h));
  float sd = max(dot(d, s), 0.0);
  col += vec3(1.0, 0.6, 0.3) * pow(sd, 8.0) * 0.6 + vec3(1.0, 0.85, 0.6) * pow(sd, 600.0) * 4.0;
  float c = clouds(d, 0.6, 0.48, 0.01);
  vec3 cloudCol = mix(vec3(0.45, 0.30, 0.40), vec3(1.0, 0.65, 0.45), pow(sd, 3.0) + 0.2);
  col = mix(col, cloudCol, c * 0.85);
  col += stars(d, 0.02) * smoothstep(0.3, 0.8, h) * 0.6;
  return vec4(col, 1.0);
}
