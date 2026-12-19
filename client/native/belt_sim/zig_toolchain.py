# Zig as godot-cpp's cross compiler (build_cross.py): the shared part of zig_tools/{linux,macos,windows}.py,
# which godot-cpp's SConstruct loads instead of its own platform tools when given custom_tools=zig_tools.
# The host is Windows, where SCons sets up MSVC's command lines and file names; these put GNU-style ones
# (gcc, g++, gnulink, ar) in their place and run `zig cc` / `zig c++` / `zig ar` for the target in the
# environment variable ZIG_TARGET (e.g. x86_64-linux-gnu.2.28), zig itself from ZIG (build_cross.py finds it).
import os
import subprocess
import tempfile

from SCons.Variables import BoolVariable


def options(opts, platform):
	# The variables godot-cpp's own tools declare and its common code reads.
	opts.Add(BoolVariable("use_llvm", "(zig: always clang)", False))
	if platform == "linux":
		opts.Add(BoolVariable("use_static_cpp", "(zig: libc++ is always linked statically)", True))
	if platform == "windows":
		opts.Add(BoolVariable("use_mingw", "(zig: always the GNU ABI)", True))
		opts.Add("mingw_prefix", "(unused with zig)", "")
	if platform == "macos":
		opts.Add("macos_deployment_target", "(in ZIG_TARGET with zig)", "default")
		opts.Add("macos_sdk_path", "(unused with zig: it has its own)", "")


def _spawn(sh, escape, cmd, args, env):
	# CreateProcess directly (no cmd.exe and its 8,191-character limit); a longer line (godot-cpp's archive
	# holds ~1,000 objects) goes to zig in a response file: zig <cc|c++|ar> @file.
	full = dict(os.environ)
	full.update({k: str(v) for k, v in env.items()})
	line = " ".join(args)
	rsp = None
	if len(line) > 30000:
		fd, rsp = tempfile.mkstemp(suffix=".rsp", prefix="zig-")
		with os.fdopen(fd, "w", encoding="utf-8") as f:
			f.write(" ".join(args[2:]))
		line = " ".join(args[:2]) + ' "@' + rsp + '"'
	try:
		proc = subprocess.run(line, env=full)
		return proc.returncode
	finally:
		if rsp:
			os.remove(rsp)


def generate(env, platform):
	zig = os.environ.get("ZIG", "")
	target = os.environ.get("ZIG_TARGET", "")
	if not zig or not target:
		raise ValueError("zig_tools: run through client/native/belt_sim/build_cross.py (ZIG and ZIG_TARGET unset)")
	for tool in ("gcc", "g++", "gnulink", "ar"):
		env.Tool(tool)
	zig_cmd = '"' + zig + '"' if " " in zig else zig
	env.Replace(
		CC=zig_cmd + " cc", CXX=zig_cmd + " c++", SHCC="$CC", SHCXX="$CXX",
		LINK=zig_cmd + " c++", SHLINK="$LINK", LDMODULE="$SHLINK",
		AR=zig_cmd + " ar", ARFLAGS=["rcs"], RANLIB=zig_cmd + " ranlib", RANLIBCOM="",
		# MSVC's leftovers (/nologo, /TP ...) and its prefixes and suffixes, GNU's instead.
		CCFLAGS=[], CFLAGS=[], CXXFLAGS=[], LINKFLAGS=[], SHLINKFLAGS=["$LINKFLAGS", "-shared"],
		_CCCOMCOM="$CPPFLAGS $_CPPDEFFLAGS $_CPPINCFLAGS",
		CPPDEFPREFIX="-D", CPPDEFSUFFIX="", INCPREFIX="-I", INCSUFFIX="",
		LIBDIRPREFIX="-L", LIBDIRSUFFIX="", LIBLINKPREFIX="-l", LIBLINKSUFFIX="",
		OBJPREFIX="", OBJSUFFIX=".o", SHOBJPREFIX="",
		# belt_sim's own objects sit beside its sources: one name per target, so targets never share one
		# (".o": zig's linker goes by the extension).
		SHOBJSUFFIX=".{}.{}.{}.o".format(platform, env["target"], env["arch"]),
		LIBPREFIX="lib", LIBSUFFIX=".a", LIBPREFIXES=["lib"], LIBSUFFIXES=[".a"],
		SHLIBPREFIX="" if platform == "windows" else "lib",
		SHLIBSUFFIX={"linux": ".so", "macos": ".dylib", "windows": ".dll"}[platform],
		SPAWN=_spawn,
	)
	env.Append(CCFLAGS=["-target", target], LINKFLAGS=["-target", target])
	if platform == "linux":
		env.Append(CCFLAGS=["-fPIC"], LINKFLAGS=["-pthread"])
		env.Append(CPPDEFINES=["LINUX_ENABLED", "UNIX_ENABLED"])
	elif platform == "macos":
		env.Append(CPPDEFINES=["MACOS_ENABLED", "UNIX_ENABLED"])
		# The dylib's own name (LC_ID_DYLIB) is otherwise the full path it was linked at; Godot opens it by path.
		env.Append(LINKFLAGS=["-Wl,-install_name,@rpath/${TARGET.file}"])
	elif platform == "windows":
		env.Append(CPPDEFINES=["WINDOWS_ENABLED"])
		env["use_mingw"] = True
	# zig's own headers (libc++, glibc, macOS's) are under its install, in the user's folder: keep that out of
	# __FILE__ in the binary (no change to godot-cpp's objects between worktrees: the same everywhere).
	zig_root = os.path.dirname(os.path.abspath(zig))
	env.Append(CCFLAGS=["-ffile-prefix-map=" + zig_root.rstrip("/\\") + os.sep + "=zig" + os.sep])
	if env["lto"] == "auto":
		env["lto"] = "none"

	import common_compiler_flags  # godot-cpp's tools folder, on sys.path from its SConstruct

	common_compiler_flags.generate(env)
