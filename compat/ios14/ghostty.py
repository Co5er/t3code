"""Retarget the pinned Ghostty source tree and inspect its arm64 Mach-O archive members."""
import argparse
import collections
from pathlib import Path
import struct
import subprocess

REVISION = "cf8edc23f3a6a87a96e41a90013e89e987d34980"
ARM64 = 0x0100000C
IOS, IOS_SIMULATOR = 2, 7


def retarget(root):
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
    if revision != REVISION:
        raise ValueError("Expected T3's pinned Ghostty fork")
    config = root / "src/build/Config.zig"
    source = config.read_text()
    target = ".ios => .{ .semver = .{\n            .major = 16,"
    if source.count(target) != 1:
        raise ValueError("Unexpected iOS deployment configuration")
    config.write_text(source.replace(target, target.replace("16,", "14,")))
    # Omit the unrelated Mac library from the universal packaging step. Leave
    # both iOS slices, rendering, custom I/O, C++ shims and Metal shaders intact.
    project = root / "src/build/GhosttyXCFramework.zig"
    source = project.read_text()
    first = source.index("    // Universal macOS build")
    last = source.index("    // Native macOS build", first)
    source = source[:first] + source[last:]
    first = source.index("                .{\n                    .library = macos_universal.output,")
    last = source.index("                .{\n                    .library = ios.output,", first)
    project.write_text(source[:first] + source[last:])


def members(data):
    if data[:4] == b"\xca\xfe\xba\xbe":
        count, = struct.unpack_from(">I", data, 4)
        slices = [struct.unpack_from(">5I", data, 8 + 20 * i) for i in range(count)]
        (_, _, start, size, _), = [s for s in slices if s[0] == ARM64]
        data = data[start:start + size]
    if data[:8] != b"!<arch>\n":
        raise ValueError("Expected arm64 static library")
    pos = 8
    while pos < len(data):
        header = data[pos:pos + 60]
        if header[58:60] != b"\x60\n":
            raise ValueError("Invalid archive header")
        size = int(header[48:58])
        pos += 60
        member = data[pos:pos + size]
        if len(member) != size:
            raise ValueError("Truncated archive")
        pos += size + size % 2
        name = header[:16].strip()
        if name.startswith(b"#1/"):
            n = int(name[3:])
            name, member = member[:n].rstrip(b"\0"), member[n:]
        if name.startswith(b"__.SYMDEF") or name in (b"/", b"//"):
            continue
        yield name, member


def deployment(name, member):
    magic, cpu, _, kind, count = struct.unpack_from("<5I", member)
    if (magic, cpu, kind) != (0xFEEDFACF, ARM64, 1):
        raise ValueError(f"Not an arm64 object: {name!r}")
    pos = 32
    for _ in range(count):
        command, size = struct.unpack_from("<II", member, pos)
        if command == 0x32:  # LC_BUILD_VERSION
            return struct.unpack_from("<II", member, pos + 8)
        if command == 0x25:  # LC_VERSION_MIN_IPHONEOS
            return IOS, struct.unpack_from("<I", member, pos + 8)[0]
        pos += size
    raise ValueError(f"Missing deployment command: {name!r}")


def verify(path, platform):
    versions = collections.Counter(deployment(name, obj) for name, obj in members(path.read_bytes()))
    if not versions:
        raise ValueError("No object files")
    for (actual, version), count in sorted(versions.items()):
        print(f"{path.parent.name}: {count} objects, platform {actual}, "
              f"minOS {version >> 16}.{(version >> 8) & 255}.{version & 255}", flush=True)
    if any(actual != platform or version > 14 << 16 for actual, version in versions):
        raise ValueError(f"Wrong platform or minOS too high: {path}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["revision", "retarget", "verify"])
    parser.add_argument("root", type=Path, nargs="?")
    args = parser.parse_args()
    if args.action == "revision":
        print(REVISION)
    elif args.action == "retarget":
        retarget(args.root)
    else:
        for directory, platform in [("ios-arm64", IOS), ("ios-arm64-simulator", IOS_SIMULATOR)]:
            verify(args.root / directory / "libghostty-fat.a", platform)
