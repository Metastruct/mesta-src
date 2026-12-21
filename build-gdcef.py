"""Drive Lecrapouille/gdcef's build.py for our local Godot build, without its admin check.

Usage (inside a VS 2022 x64 env, see build-gdcef.cmd):
    python -I build-gdcef.py <path-to-gdcef-checkout> [step ...]
Steps (default: all): cpp cef wrapper assets ext gdextension

Differences from running build.py directly:
  * no "run as Administrator" requirement (that is only for demo symlinks);
  * GODOT_VERSION = 4.8 (godot-cpp 10.x with api_version=4.8);
  * SCons from this venv, -j3 instead of all cores;
  * demos are not cloned/copied (we use a directory junction instead, no admin needed).
"""
import importlib.util
import os
import sys

gdcef_dir = os.path.abspath(sys.argv[1])
steps = sys.argv[2:] or ["cpp", "cef", "wrapper", "assets", "ext", "gdextension"]

spec = importlib.util.spec_from_file_location("gdcef_build", os.path.join(gdcef_dir, "build.py"))
b = importlib.util.module_from_spec(spec)
spec.loader.exec_module(b)  # only defines things; main is behind __name__ guard

b.GODOT_VERSION = os.environ.get("GDCEF_GODOT_VERSION", "4.8")
b.THIRDPARTY_GODOT_PATH = os.path.join(b.GDCEF_THIRDPARTY_PATH, "godot-" + b.GODOT_VERSION)
b.GODOT_CPP_API_PATH = os.path.join(b.THIRDPARTY_GODOT_PATH, "cpp")
b.SCONS = [sys.executable, "-I", "-m", "SCons"]
b.NPROC = os.environ.get("GDCEF_JOBS", "3")

# godot-cpp 10.0.0 ships API JSONs only up to 4.7. Build against the API dumped from OUR
# editor instead (godot --headless --dump-extension-api --dump-gdextension-interface-json).
gdext_dir = os.environ.get("GDCEF_GDEXT_DIR")
if gdext_dir:
    def _cpp_args():
        return ["target=" + b.GODOT_CPP_TARGET, "use_static_cpp=no",
                "gdextension_dir=" + os.path.abspath(gdext_dir)]
    b.godot_cpp_scons_extra_args = _cpp_args

b.log_godot_build_target()
if "cpp" in steps:
    b.download_godot_cpp()
    b.compile_godot_cpp()
if "cef" in steps:
    b.download_cef()
if "wrapper" in steps:
    b.compile_cef()  # builds libcef_dll_wrapper only (CEF itself is prebuilt)
if "assets" in steps:
    b.copy_cef_assets()
    b.create_version_file()
if "ext" in steps:
    b.compile_gdnative_cef(b.GDCEF_PATH)
    b.compile_gdnative_cef(b.GDCEF_PROCESSES_PATH)
if "gdextension" in steps:
    b.create_gdextension_file()
print("build-gdcef: done:", steps)
