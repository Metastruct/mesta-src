// Vertex stage for maps from a file (client/bigmap.lua). colour: square root of the colour, a = two half bytes (what
// pattern it has, how it shines) or the opacity; light: square root of the lamps' light, a = how much sky is seen;
// sheet: where on the map's sheet of light, for flat faces instead of light.
layout(location = 0) in vec2 oct; // the normal, folded into a square
layout(location = 1) in vec4 colour;
#ifdef SHEET
layout(location = 2) in vec2 sheet;
layout(location = 0) out vec2 sheetUV;
#else
layout(location = 2) in vec4 light;
layout(location = 0) out vec4 cornerLight;
#endif
layout(location = 1) out vec3 tint;
layout(location = 2) flat out float kind;
layout(location = 3) out vec3 spot; // where on the part itself, and which way it faces there:
layout(location = 4) out vec3 facing; // the pattern stays on a door that turns

vec4 lovrmain() {
  vec2 f = oct * 2.0 - 1.0;
  vec3 n = vec3(f, 1.0 - abs(f.x) - abs(f.y));
  float t = max(-n.z, 0.0);
  n.xy += vec2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
  Normal = NormalMatrix * normalize(n);
  spot = VertexPosition.xyz;
  facing = abs(normalize(n));
  tint = colour.rgb;
  kind = floor(colour.a * 255.0 + 0.5);
#ifdef SHEET
  sheetUV = sheet;
#else
  cornerLight = light;
#endif
  return DefaultPosition;
}
