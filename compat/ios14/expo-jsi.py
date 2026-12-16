"""Use Expo's existing synchronous capture adapter with Xcode 26.3 / Swift 6.2."""
import json
from pathlib import Path
import sys

root = Path(sys.argv[1]).resolve()
package = json.loads((root / "package.json").read_text(encoding="utf-8"))
if (package["name"], package["version"]) != ("expo-modules-jsi", "58.0.23"):
    raise ValueError("Check the Expo JSI version")

path = root / "apple/Sources/ExpoModulesJSI/Runtime/Values/JavaScriptObject.swift"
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
staged = path.with_suffix(".swift.tmp")
with staged.open("x", encoding="utf-8") as target:
    target.write(prefix + body)
staged.replace(path)
