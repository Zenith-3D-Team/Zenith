# godot-cpp's "windows" platform built with Zig (custom_tools=zig_tools; client/native/belt_sim/build_cross.py).
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import zig_toolchain  # noqa: E402


def options(opts):
	zig_toolchain.options(opts, "windows")


def exists(env):
	return True


def generate(env):
	zig_toolchain.generate(env, "windows")
