vec4 lovrmain() {
  vec3 d = normalize(Normal);
  float n1 = fbm(d * 2.5 + vec3(0.0, Time * 0.005, 0.0));
  float n2 = fbm(d * 5.0 + 10.0);
  vec3 col = vec3(0.01, 0.0, 0.02);
  col += vec3(0.5, 0.1, 0.6) * pow(n1, 3.0) * 1.6;
  col += vec3(0.1, 0.4, 0.7) * pow(n2, 4.0) * 1.8;
  col += stars(d, 0.08) * 1.2;
  float sd = max(dot(d, normalize(sunDir.xyz)), 0.0);
  col += vec3(1.0, 0.8, 0.6) * pow(sd, 2000.0) * 8.0 + vec3(0.6, 0.4, 0.8) * pow(sd, 30.0) * 0.3;
  return vec4(col, 1.0);
}
