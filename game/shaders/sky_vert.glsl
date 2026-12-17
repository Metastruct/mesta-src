// Fullscreen triangle that outputs a world space view ray in Normal for sky shaders.
vec4 lovrmain() {
  float x = -1.0 + float((VertexIndex & 1) << 2);
  float y = -1.0 + float((VertexIndex & 2) << 1);
  vec4 ray = InverseProjection * vec4(x, y, 1.0, 1.0);
  Normal = transpose(mat3(View)) * (ray.xyz / ray.w);
  UV = vec2(x, y) * 0.5 + 0.5;
  return vec4(x, y, 0.0, 1.0);
}
