import { createContext, use, useSyncExternalStore } from "react";

/**
 * Only rows around the viewport enable swipe gestures and render actions.
 * Project rows can defer their native gestures. Never swap controls under a finger.
 */
export function createSwipeRowActivation() {
  let activeKeys = new Set<string>();
  // Turning a row's swipe gesture off ends a swipe in progress, so changes
  // wait until every finger that started on the list has lifted.
  const listTouches = new Set<string>();
  let pending: { keys: readonly string[]; staged?: ReadonlySet<string> } | null = null;
  let frame: number | null = null;
  const listeners = new Set<() => void>();
  const cancelPending = () => {
    if (frame !== null) cancelAnimationFrame(frame);
    frame = null;
    pending = null;
  };
  const apply = (budget: number) => {
    if (!pending || listTouches.size > 0) return;
    const { keys, staged } = pending;
    const next = new Set<string>();
    let remaining = false;
    for (const key of keys) {
      if (staged?.has(key) && !activeKeys.has(key)) {
        if (budget === 0) {
          remaining = true;
          continue;
        }
        budget--;
      }
      next.add(key);
    }
    if (!remaining) cancelPending();
    else if (frame === null) {
      frame = requestAnimationFrame(() => {
        frame = null;
        apply(2);
      });
    }
    if (next.size === activeKeys.size && [...next].every((key) => activeKeys.has(key))) return;
    activeKeys = next;
    for (const listener of listeners) listener();
  };
  return {
    cancelPending,
    subscribe(listener: () => void) {
      listeners.add(listener);
      return () => void listeners.delete(listener);
    },
    isActive: (key: string) => activeKeys.has(key),
    activate(keys: readonly string[], staged?: ReadonlySet<string>) {
      pending = { keys, staged };
      apply(0);
    },
    trackTouches(started: ReadonlyArray<string>, onScreen: ReadonlyArray<string>) {
      for (const id of started) listTouches.add(id);
      for (const id of listTouches) if (!onScreen.includes(id)) listTouches.delete(id);
      apply(0);
    },
  };
}

export type SwipeRowActivation = ReturnType<typeof createSwipeRowActivation>;

export const SwipeRowActivationContext = createContext<SwipeRowActivation | null>(null);

const subscribeNever = () => () => {};

export function useSwipeRowDormant(key: string | undefined): boolean {
  const activation = use(SwipeRowActivationContext);
  return useSyncExternalStore(
    activation?.subscribe ?? subscribeNever,
    () => activation !== null && key !== undefined && !activation.isActive(key),
  );
}
