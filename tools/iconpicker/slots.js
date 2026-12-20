// The menu entries that want an icon. Add or remove slots here, then reload the page.
// ids are what the exported selection.json uses as keys; the game code will map them
// to the buttons in game/client/menus.lua (main menu) and the toolgun addon (tool menu).
window.SLOT_GROUPS = [
  { name: 'Main menu (game/client/menus.lua)', slots: [
    { id: 'menu.weapons',    label: 'Weapons',                 hint: 'main menu button: opens the weapon list' },
    { id: 'menu.tools',      label: 'Tools & props',            hint: 'main menu button: opens the tool gun menu' },
    { id: 'menu.players',    label: 'Players',                  hint: 'main menu button: opens the scoreboard' },
    { id: 'menu.avatar',     label: 'Avatar',                   hint: 'main menu button: opens the avatar picker' },
    { id: 'menu.acts',       label: 'Acts',                     hint: 'main menu button: opens the acts list' },
    { id: 'menu.close',      label: 'Close',                    hint: 'main menu button' },
    { id: 'menu.vr_wristchat', label: 'Chat on wrist (VR)',     hint: 'main menu toggle, VR only' },
    { id: 'menu.vr_turning', label: 'Turning: snap/smooth (VR)', hint: 'main menu toggle, VR only' },
    { id: 'menu.vr_typechat', label: 'Type chat (VR)',          hint: 'main menu button, VR only' },
  ]},
  { name: 'Scoreboard (game/client/menus.lua)', slots: [
    { id: 'scoreboard.localtime', label: 'Local time header', hint: 'scoreboard column header: a clock icon instead of the words "local time"' },
  ]},
  { name: 'Radio addon (game/addons/radio)', slots: [
    { id: 'radio.power', label: 'Power toggle', hint: 'radio panel: the on/off toggle shows this icon instead of the words "On"' },
  ]},
  { name: 'Tool menu (game/addons/toolgun)', slots: [
    { id: 'tool.remove',     label: 'Remover',      hint: 'toolgun menu: click removes a prop, kills players' },
    { id: 'tool.spawn',      label: 'Prop Spawner', hint: 'toolgun menu: spawns the chosen prop' },
    { id: 'tool.weld',       label: 'Weld',         hint: 'toolgun menu: weld two props' },
    { id: 'tool.nocollide',  label: 'No Collide',   hint: 'toolgun menu: props pass through each other' },
    { id: 'tool.measure',    label: 'Measure',      hint: 'toolgun menu: drag to measure a distance' },
    { id: 'tool.text',       label: 'Text',         hint: 'toolgun menu: place floating text' },
  ]},
];