import { createContext, use, type ComponentProps } from "react";
import { Platform } from "react-native";
import { cn } from "../../lib/cn";
import { NativeScrollView as ScrollView } from "../../native/NativeScrollViewMarker";

export const ScreenScrollViewBottomInset = createContext(0);
// Set only when the native workspace has already placed the viewport below the header.
export const ScreenScrollViewManualBottomInset = createContext<number | null>(null);
/**
 * The screen's surface class. UIKit's scroll-edge material under the header takes the scroll
 * view's own color; a clear scroll view gets the system's near-white bar over the screen's surface.
 */
export const ScreenScrollViewSurface = createContext<string | undefined>(undefined);

export function ScreenScrollView(props: ComponentProps<typeof ScrollView>) {
  const bottomInset = use(ScreenScrollViewBottomInset);
  const manualBottom = use(ScreenScrollViewManualBottomInset);
  const manual = manualBottom !== null && props.contentInsetAdjustmentBehavior === "automatic";
  const clearance = manual ? Math.max(manualBottom, bottomInset) : bottomInset;
  const surface = use(ScreenScrollViewSurface);
  return (
    <ScrollView
      {...props}
      contentInsetAdjustmentBehavior={manual ? "never" : props.contentInsetAdjustmentBehavior}
      automaticallyAdjustContentInsets={manual ? false : props.automaticallyAdjustContentInsets}
      className={Platform.OS === "ios" && surface ? cn(surface, props.className) : props.className}
      contentInset={
        Platform.OS === "ios" && clearance > 0
          ? { ...props.contentInset, bottom: (props.contentInset?.bottom ?? 0) + clearance }
          : props.contentInset
      }
      contentContainerStyle={[
        props.contentContainerStyle,
        Platform.OS === "android" && {
          width: "100%",
          maxWidth: 720,
          alignSelf: "center",
        },
      ]}
    />
  );
}
