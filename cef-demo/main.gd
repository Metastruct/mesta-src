# Minimal gdcef page view: loads a URL into a TextureRect, forwards mouse/keys,
# prints FPS + memory every 2 s. Args after "--": url=<url> quit_after=<seconds> shot=<png path, taken at 10 s>
extends Control

var url := "https://example.com/"
var quit_after := 0.0
var shot := ""
var shot_done := false
var browser = null
var t := 0.0
var t_print := 0.0

func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("url="): url = a.substr(4)
		elif a.begins_with("quit_after="): quit_after = float(a.substr(11))
		elif a.begins_with("shot="): shot = a.substr(5)
	if not $CEF.initialize({"incognito": true, "locale": "en-US"}):
		push_error("CEF init failed: " + $CEF.get_error())
		get_tree().quit(1)
		return
	print("CEF version: ", $CEF.get_full_version())
	await get_tree().process_frame
	browser = $CEF.create_browser(url, $Page, {"javascript": true, "webgl": true, "frame_rate": 60})
	browser.connect("on_page_loaded", func(code, node): print("loaded ", node.get_url(), " http=", code))
	browser.connect("on_page_failed_loading", func(aborted, err, node): print("load failed: ", err))
	$Page.gui_input.connect(_page_input)

func _page_input(e: InputEvent) -> void:
	if browser == null: return
	if e is InputEventMouseMotion:
		browser.set_mouse_moved(e.position.x, e.position.y)
	elif e is InputEventMouseButton:
		if e.button_index == MOUSE_BUTTON_WHEEL_UP: browser.set_mouse_wheel_vertical(2)
		elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN: browser.set_mouse_wheel_vertical(-2)
		elif e.button_index == MOUSE_BUTTON_LEFT:
			if e.pressed: browser.set_mouse_left_down()
			else: browser.set_mouse_left_up()

func _input(e: InputEvent) -> void:
	if browser != null and e is InputEventKey:
		browser.set_key_pressed(e.unicode if e.unicode != 0 else e.keycode,
			e.pressed, e.shift_pressed, e.alt_pressed, e.is_command_or_control_pressed())

func _process(delta: float) -> void:
	t += delta
	t_print += delta
	if t_print >= 2.0:
		t_print = 0.0
		var s := "fps=%d  static_mem=%.1f MB  t=%.0fs  %s" % [Engine.get_frames_per_second(),
			Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0, t, url]
		$Stats.text = s
		print(s)
	if shot != "" and not shot_done and t >= 10.0:
		shot_done = true
		get_viewport().get_texture().get_image().save_png(shot)
		print("screenshot: ", shot)
	if quit_after > 0.0 and t >= quit_after:
		get_tree().quit()
