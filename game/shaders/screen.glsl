// The screens on a map (client/gsurface.lua): boxes, letters and pictures in one mesh. Letters come from the font's distance
// fields, so their edges are as sharp as the view allows at any distance. #define VERTEX or FRAGMENT comes first
#ifdef VERTEX
in float Kind; // 0 one colour, 1 a letter, 2 a picture
out vec4 tint;
flat out float kind;
vec4 lovrmain() {
  tint = vec4(gammaToLinear(VertexColor.rgb), VertexColor.a) * PassColor;
  kind = Kind;
  return DefaultPosition;
}
#else
in vec4 tint;
flat in float kind;

float covered(vec2 uv, float range) {
  vec3 d = getPixel(ColorTexture, uv).rgb;
  float edge = max(min(d.r, d.g), min(max(d.r, d.g), d.b)) - .5;
  return clamp(edge * range + .5, 0., 1.);
}

vec4 lovrmain() {
  vec2 x = dFdx(UV), y = dFdy(UV);
  if (kind < .5) return tint;
  if (kind > 1.5) return tint * getPixel(ColorTexture, UV);
  // the field's range in pixels of the view; four looks into each pixel keep small and slanted letters whole
  float range = .5 * dot(Material.sdfRange, 1. / max(abs(x) + abs(y), vec2(1e-7)));
  range = max(range, .5) * 2.;
  float a = .25 * (covered(UV + .125 * x + .375 * y, range) + covered(UV - .375 * x + .125 * y, range)
    + covered(UV - .125 * x - .375 * y, range) + covered(UV + .375 * x - .125 * y, range));
  return vec4(tint.rgb, tint.a * a);
}
#endif
