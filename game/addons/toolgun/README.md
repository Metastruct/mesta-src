# toolgun addon

The Tool Gun (GMod style), weapon slot 6. Hold Q (VR: the main menu's Tools page) for the tool menu: the tools on the
left, the chosen tool's settings on the right. Tools: Remover, Prop Spawner, Weld, Rope, Hinge, No Collide,
Measure and Text (addons/textscreen). Z undoes your last spawned prop or pen stroke. The server hook
`CanTool(ply, trace, mode)` can refuse a tool shot. The right click of Weld, Rope / Hinge and No Collide (unweld, cut,
collide again) works on the prop you aim at but keeps its links to props `CanTool` keeps you off (someone else's
protected prop, `addons/propprotect`), and says how many it kept. The code: `lua/autorun/shared/toolgun.lua`.

The 3D pen used to be a tool here; it is now a pen you pick up in the world: see addons/pen.