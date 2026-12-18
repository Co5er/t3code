import { Platform } from "react-native";

// SF Symbols 3+ names used by the app mapped to symbols verified present on iOS 14.7.1.
const IOS14_SF_SYMBOL_FALLBACKS: Readonly<Record<string, string>> = {
  "line.3.horizontal": "line.horizontal.3",
  "line.3.horizontal.decrease": "line.horizontal.3.decrease",
  "line.3.horizontal.decrease.circle": "line.horizontal.3.decrease.circle",
  "line.3.horizontal.decrease.circle.fill": "line.horizontal.3.decrease.circle.fill",
  "circle.lefthalf.filled": "circle.lefthalf.fill",
  "circle.inset.filled": "largecircle.fill.circle",
  "circle.dashed.inset.filled": "circle.dashed",
  "document.on.document": "doc.on.doc",
  // oxlint-disable-next-line t3code/no-mobile-pull-request-glyph-literals -- maps iOS 15+ SF Symbol name to its iOS 14 equivalent
  "square.3.layers.3d": "square.stack.3d.up",
  "bubble.left.and.text.bubble.right": "bubble.left.and.bubble.right",
  "chevron.left.forwardslash.chevron.right": "chevron.left.slash.chevron.right",
  "rectangle.portrait.and.arrow.right": "arrow.right.square",
  "questionmark.bubble": "questionmark.circle",
  "cable.connector": "link",
  "person.badge.clock": "clock",
  "point.3.connected.trianglepath.dotted": "point.topleft.down.curvedto.point.bottomright.up",
  "text.word.spacing": "text.alignleft",
  flask: "wand.and.stars",
  brain: "cpu",
};

export function resolveIos14SfSymbol(name: string): string {
  if (Platform.OS !== "ios" || Number.parseInt(String(Platform.Version), 10) !== 14) {
    return name;
  }
  return IOS14_SF_SYMBOL_FALLBACKS[name] ?? name;
}
