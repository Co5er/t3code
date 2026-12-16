"""Use a response delegate instead of URLSession.AsyncBytes on iOS 14."""
import json
from pathlib import Path
import sys

root = Path(sys.argv[1]).resolve()
package = json.loads((root / "package.json").read_text())
if (package["name"], package["version"]) != ("expo-sharing", "58.0.23"):
    raise ValueError("Check the Expo Sharing version")
path = root / "ios/ResolveUrlContentDetails.swift"
source = path.read_text()
start = source.index("  // Allows us to get just the http response header")
end = source.index("  guard let httpResponse", start)
if "URLSession.shared.bytes(for: request)" not in source[start:end]:
    raise ValueError("Unexpected response handling")
helper = Path(__file__).with_name("ShareHeaders.swift").read_text()
staged = path.with_suffix(".swift.tmp")
with staged.open("x") as target:
    target.write(helper + "\n" + source[:start] + """  let response: URLResponse
  if #available(iOS 15.0, *) {
    response = try await URLSession.shared.bytes(for: request).1
  } else {
    response = try await ShareHeaders.read(request)
  }

""" + source[end:])
staged.replace(path)
