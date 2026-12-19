# textscreen

Floating text in the world, like GMod's 3D2D textscreens. Place it with the Tool Gun's **Text** tool.

- Click: place the text where you aim, facing you. It spawns frozen, so it floats; the physics gun moves it,
  reload with the physics gun unfreezes it, the Remover removes it, Z undoes it.
- Right click a text: give it your current text, size and font.
- `!text <words>` in chat (or `textscreen_text <words>` in the console) sets the text; `\n` starts a new line.
  Up to 200 characters.
- The tool menu (hold Q) sets the size (line height, 0.05 to 1.5 m; `textscreen_size`) and the font
  (`textscreen_font`: 1 = LÖVR's default sans, 2 = the system monospace font the console uses).

Each text is a prop with a thin invisible box collider sized to the text (estimated from the character count, since
the server has no fonts). It reads from both sides and casts no shadow.

Net messages: `textscreen_set` (prop id, text, size, font; empty text = gone), `textscreen_full` (all of them, to a
joining player), `textscreen_settings` (a player's tool settings). Uses the `PropRemoved` server hook and the
`DrawProp` client hook (`pr.customDraw`).
