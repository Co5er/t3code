"""Keep symbol size, weight and color when layered configurations are unavailable."""
import json
from pathlib import Path
import sys


def adapt(root):
    package = json.loads((root / "package.json").read_text())
    if (package["name"], package["version"]) != ("expo-symbols", "58.0.5"):
        raise ValueError("Check the new Expo Symbols source before applying the iOS 14 adapter")
    view = root / "ios/SymbolView.swift"
    source = view.read_text()
    config = "    switch symbolType {"
    render = "    imageView.preferredSymbolConfiguration = getSymbolConfig()"
    if source.count(config) != 1 or source.count(render) != 1 or "if #unavailable(iOS 15.0)" in source:
        raise ValueError("Expected a fresh Expo Symbols checkout")
    source = source.replace(config, """    guard #available(iOS 15.0, *) else { return config }
    switch symbolType {""")
    source = source.replace(render, render + """

    if #unavailable(iOS 15.0) {
      // iOS 14 renders multicolor symbols in original mode. For layered
      // styles, retain the primary tint and let UIKit size the symbol.
      switch symbolType {
      case .multicolor:
        imageView.image = image.withRenderingMode(.alwaysOriginal)
      case .hierarchical:
        imageView.image = image.withTintColor(tint ?? .systemBlue, renderingMode: .alwaysOriginal)
      case .palette:
        if let color = palette.first ?? tint {
          imageView.image = image.withTintColor(color, renderingMode: .alwaysOriginal)
        }
      case .monochrome:
        if let tint { imageView.image = image.withTintColor(tint, renderingMode: .alwaysOriginal) }
      }
      return
    }""")
    # Replace this file without rewriting a pnpm store hard link.
    staged = view.with_suffix(".swift.tmp")
    with staged.open("x") as target:
        target.write(source)
    staged.replace(view)


if __name__ == "__main__":
    adapt(Path(sys.argv[1]).resolve())
