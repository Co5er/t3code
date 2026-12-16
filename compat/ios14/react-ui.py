"""Adapt the iPhone UI dependencies in the generated workspace, before CocoaPods."""
import json
from pathlib import Path
import sys

modules = Path(sys.argv[1])
screens = modules / "react-native-screens/ios"
markdown = modules / "react-native-enriched-markdown/ios"
worklets = modules / "react-native-worklets/apple/worklets/apple"
changes = {}
for name, version in [("react-native-screens", "5.0.0-t3.63"),
                      ("react-native-enriched-markdown", "1.2.0-t3.19"),
                      ("react-native-worklets", "0.14.0")]:
    package = json.loads((modules / name / "package.json").read_text(encoding="utf-8"))
    if (package["name"], package["version"]) != (name, version):
        raise ValueError(f"Review the native views in {name}")


def replace(path, before, after, count=1):
    source = changes[path] if path in changes else path.read_text(encoding="utf-8")
    if source.count(before) != count:
        raise ValueError(f"Review {path.name} around {before[:80]}")
    changes[path] = source.replace(before, after)


def guarded(path, line, fallback="", version="15.0"):
    indent = line[:len(line) - len(line.lstrip())]
    result = f"{indent}if (@available(iOS {version}, *)) {{\n  {line}\n{indent}}}"
    if fallback:
        result += f" else {{\n{indent}  {fallback}\n{indent}}}"
    replace(path, line, result)


# Keep adaptive frame selection on 14 without referencing CAFrameRateRange
# in the worklet queue's static initializers or ivars.
queue = worklets / "AnimationFrameQueue.mm"
replace(queue, "namespace FrameRateRange {\n", "namespace FrameRateRange {\nstruct Rate { float minimum, maximum, preferred; };\n")
for label, fps in [("BEST", "60, 120, 120"), ("STANDARD", "30, 60, 60"),
                   ("LOW", "24, 30, 30"), ("POOR", "10, 24, 24")]:
    replace(queue, f"const auto {label} = CAFrameRateRangeMake({fps});", f"constexpr Rate {label}{{{fps}}};")
replace(queue, "CAFrameRateRange ", "FrameRateRange::Rate ", 2)
replace(queue, "    displayLink_.preferredFrameRateRange = frameRateRange;", """    if (@available(iOS 15.0, *)) {
      displayLink_.preferredFrameRateRange =
          CAFrameRateRangeMake(frameRateRange.minimum, frameRateRange.maximum, frameRateRange.preferred);
    } else {
      displayLink_.preferredFramesPerSecond = static_cast<NSInteger>(frameRateRange.preferred);
    }""")
for file, link in [("views/ENRMTextTiles.m", "_effectsLink"), ("segments/TableContainerView.m", "_widthsLink"),
                   ("segments/ENRMTableIOSGridView.m", "_rowFadeLink"), ("utils/ENRMStreamingPacer.mm", "_link")]:
    fps = 30 if link == "_link" else 60
    line = ("      " if fps == 30 else "    ") + f"{link}.preferredFrameRateRange = CAFrameRateRangeMake({fps // 2}, {fps}, {fps});"
    guarded(markdown / file, line, f"{link}.preferredFramesPerSecond = {fps};")

# Before iOS 15, UIKit finds the first scroll view itself and uses the tab
# item's standard appearance at both edges.
for kind in ["Stack", "Tabs"]:
    guarded(screens / f"react/containers/{kind.lower()}/screen/RNS{kind}ScreenComponentView.mm",
            "  [_controller setContentScrollView:scrollView forEdge:NSDirectionalRectEdgeAll];")
guarded(screens / "core/containers/tabs/RNSTabBarAppearanceCoordinator.mm",
        "  tabBarItem.scrollEdgeAppearance = screenView.scrollEdgeAppearance;")
guarded(screens / "core/containers/split/RNSSplitAppearanceApplicator.mm",
        "  splitHostController.displayModeButtonVisibility = provider.displayModeButtonVisibility;", version="14.5")

# Keep selection in the upstream tracker. On 14, show subtitles inline.
header = screens / "core/containers/stack/header/RNSStackHeaderMenuCoordinator.mm"
guarded(header, "    options |= UIMenuOptionsSingleSelection;")
guarded(header, "  action.subtitle = data.subtitle;",
        'if (data.subtitle.length) action.title = [NSString stringWithFormat:@"%@ · %@", action.title, data.subtitle];')
bar = screens / "legacy/RNSBarButtonItem.mm"
guarded(bar, "    options |= UIMenuOptionsSingleSelection;")
replace(bar, "  RNSBarButtonItemAction _itemAction;", """  RNSBarButtonItemAction _itemAction;
  BOOL _relayToggle;
  BOOL _relaySelected;""")
guarded(bar, "    self.selected = [selectedNum boolValue];", "[self relaySetSelected:selectedNum.boolValue];")
guarded(bar, "      self.changesSelectionAsPrimaryAction = [changesSelectionAsPrimaryActionNum boolValue];",
        "_relayToggle = changesSelectionAsPrimaryActionNum.boolValue;")
replace(bar, "- (void)handleBarButtonItemPress:(UIBarButtonItem *)item\n{", """- (void)relaySetSelected:(BOOL)selected
{
  _relaySelected = selected;
  self.style = selected ? UIBarButtonItemStyleDone : UIBarButtonItemStylePlain;
  self.accessibilityTraits = selected ? self.accessibilityTraits | UIAccessibilityTraitSelected
                                      : self.accessibilityTraits & ~UIAccessibilityTraitSelected;
}

- (void)handleBarButtonItemPress:(UIBarButtonItem *)item
{
  if (_relayToggle) [self relaySetSelected:!_relaySelected];""")
for target in ["menu", "actionElement"]:
    guarded(bar, f"    {target}.subtitle = subtitle;")
replace(bar, "@implementation RNSBarButtonItem {", """static NSString *RelayMenuTitle(NSDictionary *dict)
{
  NSString *title = dict[@"title"];
  if (@available(iOS 15.0, *)) return title;
  NSString *subtitle = dict[@"subtitle"];
  return subtitle.length ? [NSString stringWithFormat:@"%@ · %@", title ?: @"", subtitle] : title;
}

@implementation RNSBarButtonItem {""")
replace(bar, 'WithTitle:dict[@"title"]', 'WithTitle:RelayMenuTitle(dict)', 2)

# Use the same presentation controller for the modern FormSheet component and
# legacy native stack routes. The original delegates still control dismissal.
for name in ["RelaySheet.h", "RelaySheet.mm"]:
    if (screens / name).exists():
        raise ValueError("Replica sheet source already present")
    changes[screens / name] = Path(__file__).with_name(name).read_text(encoding="utf-8")

host = screens / "core/modals/sheet/RNSSheetContentController.mm"
replace(host, '#import "RNSSheetContentController.h"', '#import "RNSSheetContentController.h"\n#import "../../../RelaySheet.h"')
replace(host, "    self.modalPresentationStyle = *modalPresentationStyle;", """    if (@available(iOS 15, *)) {
      self.modalPresentationStyle = *modalPresentationStyle;
    } else {
      [RelaySheet attachTo:self delegate:self];
    }""")
guarded(host, "  self.sheetPresentationController.delegate = self;")

config = screens / "core/modals/sheet/RNSSheetConfigurationApplicator.mm"
replace(config, '#import "RNSSheetConfigurationApplicator.h"', '#import "RNSSheetConfigurationApplicator.h"\n#import "../../../RelaySheet.h"')
replace(config, "  UISheetPresentationController *sheet = controller.sheetPresentationController;", """  if (@available(iOS 15, *)) {
    [self applyNativeSheet:controller appearance:appearanceProvider behavior:behaviorProvider reset:selectInitialDetent];
  } else {
    RelaySheet *adapter = [RelaySheet forController:controller];
    __weak RNSSheetContentController *weakController = controller;
    adapter.onChange = ^(NSInteger index) {
      RNSSheetContentController *owner = weakController;
      [owner.delegate sheetController:owner didChangeDetentIdentifier:@(index).stringValue];
    };
    adapter.expandsOnScroll = behaviorProvider.prefersScrollingExpandsWhenScrolledToEdge;
    adapter.contentHeight = behaviorProvider.contentsHeight;
    [adapter configure:behaviorProvider.detents initial:behaviorProvider.initialDetentIndex reset:selectInitialDetent
               grabber:appearanceProvider.prefersGrabberVisible radius:appearanceProvider.preferredCornerRadius
              undimmed:appearanceProvider.largestUndimmedDetentIndex];
  }
#endif
  controller.view.backgroundColor = appearanceProvider.nativeContainerBackgroundColor ?: UIColor.clearColor;
}

+ (void)applyNativeSheet:(RNSSheetContentController *)controller
              appearance:(id<RNSSheetAppearanceProvider>)appearanceProvider
                behavior:(id<RNSSheetBehaviorProvider>)behaviorProvider
                   reset:(BOOL)selectInitialDetent API_AVAILABLE(ios(15.0))
{
#if !TARGET_OS_TV
  UISheetPresentationController *sheet = controller.sheetPresentationController;""")
replace(config, """#endif // !TARGET_OS_TV

  controller.view.backgroundColor = appearanceProvider.nativeContainerBackgroundColor ?: UIColor.clearColor;""",
        "#endif // !TARGET_OS_TV")
react = screens / "react/modals/sheet/RNSSheetHostComponentView.mm"
replace(react, "  NSInteger index = [RNSSheetDetentResolver detentIndexFromDetentIdentifier:identifier forRawDetents:_detents];",
        """  NSInteger index = -1;
  if (@available(iOS 15.0, *)) {
    index = [RNSSheetDetentResolver detentIndexFromDetentIdentifier:identifier forRawDetents:_detents];
  } else if (identifier != nil) {
    index = identifier.integerValue;
  }""")

legacy = screens / "legacy/RNSScreen.mm"
replace(legacy, '#import "RNSScreen.h"', '#import "RNSScreen.h"\n#import "../RelaySheet.h"')
guarded(legacy, "      _controller.modalPresentationStyle = UIModalPresentationFormSheet;",
        "[RelaySheet attachTo:_controller delegate:self];")
replace(legacy, "  int firstDimmedDetentIndex = static_cast<int>(_sheetAllowedDetents.count);",
        """  if (@available(iOS 15, *)) {
    [self relayApplyNativeFormSheet];
    return;
  }
  RelaySheet *adapter = [RelaySheet forController:_controller];
  __weak auto weakOwner = self;
  adapter.onChange = ^(NSInteger index) { [weakOwner notifySheetDetentChangeToIndex:index isStable:YES]; };
  adapter.expandsOnScroll = _sheetExpandsWhenScrolledToEdge;
  [adapter configure:_sheetAllowedDetents initial:_sheetInitialDetent reset:NO
             grabber:_sheetGrabberVisible radius:_sheetCornerRadius
            undimmed:_sheetLargestUndimmedDetent ? _sheetLargestUndimmedDetent.integerValue : -1];
  [[self registeredContentWrapper] triggerDelegateUpdate];
}

- (void)relayApplyNativeFormSheet API_AVAILABLE(ios(15.0))
{
  int firstDimmedDetentIndex = static_cast<int>(_sheetAllowedDetents.count);""")
replace(legacy, """  UISheetPresentationController *sheet = _controller.sheetPresentationController;
  if (sheet == nil ||""", """  if (@available(iOS 15, *)) {
    [self relaySelectNativeDetent:index];
  } else {
    [[RelaySheet forController:_controller] select:index];
  }
}

- (void)relaySelectNativeDetent:(NSInteger)index API_AVAILABLE(ios(15.0))
{
  UISheetPresentationController *sheet = _controller.sheetPresentationController;
  if (sheet == nil ||""")
replace(legacy, """  if (@available(iOS 16.0, *)) {
    UISheetPresentationController *sheetController = _controller.sheetPresentationController;""",
        """  if ([RelaySheet forController:_controller] && _sheetAllowedDetents.firstObject.intValue == SHEET_FIT_TO_CONTENTS) {
    _sheetContentHeight = reactFrame.size.height;
    [RelaySheet forController:_controller].contentHeight = _sheetContentHeight + _contentWrapperBox.contentHeightErrata;
    return;
  }
  if (@available(iOS 16.0, *)) {
    UISheetPresentationController *sheetController = _controller.sheetPresentationController;""")

for path, source in changes.items():
    staged = path.with_suffix(path.suffix + ".tmp")
    with staged.open("x", encoding="utf-8") as target:
        target.write(source)
    staged.replace(path)
print(f"Adapted {len(changes)} native views and rendering sources")
