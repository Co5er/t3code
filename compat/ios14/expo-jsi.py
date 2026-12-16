"""Adapt the separate ExpoModulesJSI SwiftPM build to the iOS 14 app target."""
import argparse
import json
from pathlib import Path

from jsi_references import adapt_reference_types

parser = argparse.ArgumentParser()
parser.add_argument("package", type=Path)
parser.add_argument("--swift-6-2", action="store_true")
args = parser.parse_args()
root = args.package.resolve()
package = json.loads((root / "package.json").read_text(encoding="utf-8"))
if (package["name"], package["version"]) != ("expo-modules-jsi", "58.0.23"):
    raise ValueError("Check the Expo JSI version")

apple = root / "apple"
sources = apple / "Sources/ExpoModulesJSI"
runtime = sources / "Runtime"
changes = {}


def replace(path, before, after, count=1):
    source = path.read_text(encoding="utf-8")
    if source.count(before) != count:
        raise ValueError(f"Review {path.name} around {before}")
    changes[path] = source.replace(before, after)


# Expo starts a nested xcodebuild with env -i. Target the actual iPhone
# package, leaving the tvOS and macOS deployment targets untouched.
replace(apple / "Package.swift", '.iOS("16.4")', '.iOS("14.0")')
replace(runtime / "JavaScriptRuntimeCache.swift", "OSAllocatedUnfairLock", "RelayJSILock")
replace(runtime / "JavaScriptRuntimeScheduler.swift", "OSAllocatedUnfairLock", "RelayJSILock", 2)
replace(runtime / "JavaScriptRuntime.swift",
        "name.wholeMatch(of: /^[a-zA-Z_$][a-zA-Z0-9_$]*$/) == nil", "!relayJSIIdentifier(name)")
helper = "RelayJSICompatibility.swift"
if (sources / helper).exists():
    raise ValueError("JSI source already adapted")
changes[sources / helper] = Path(__file__).with_name(helper).read_text(encoding="utf-8")

path = runtime / "Values/JavaScriptObject.swift"
source = path.read_text(encoding="utf-8")
# The scoped allocation, synchronous actor call and destruction order are
# essential. Use the same capture as JavaScriptRuntime.createFunctionClosure
# only within this nonescaping operation. Nothing crosses a queue or suspends.
start = source.index("private func withEncodedValue(")
prefix, body = source[:start], source[start:]
capture = "nonisolated(unsafe) let slot = buffer.baseAddress!"
encode = "try encode(JavaScriptValue.Slot(slot), runtime)"
if (body.count(capture) != 1 or body.count(encode) != 1 or
        "try JavaScriptActor.assumeIsolated {\n        " + encode not in body or
        "expo.destroyValues(slot, 1)" not in body or "body(slot.pointee)" not in body):
    raise ValueError("Unexpected JSI slot lifetime")
body = body.replace(capture, "let slot = buffer.baseAddress!\n    let destination = UncheckedSendable(slot)")
body = body.replace(encode, "try encode(JavaScriptValue.Slot(destination.value), runtime)")
if args.swift_6_2:
    changes[path] = prefix + body

adapt_reference_types(apple, changes)
for path, source in changes.items():
    staged = path.with_suffix(path.suffix + ".tmp")
    with staged.open("x", encoding="utf-8") as target:
        target.write(source)
    staged.replace(path)
