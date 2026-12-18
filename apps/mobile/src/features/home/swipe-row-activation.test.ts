import { afterEach, describe, expect, it, vi } from "vite-plus/test";

import { createSwipeRowActivation } from "./swipe-row-activation";

describe("createSwipeRowActivation", () => {
  afterEach(() => vi.unstubAllGlobals());

  function frames() {
    let id = 0;
    const callbacks = new Map<number, () => void>();
    vi.stubGlobal("requestAnimationFrame", (fn: () => void) => {
      callbacks.set(++id, fn);
      return id;
    });
    vi.stubGlobal("cancelAnimationFrame", (key: number) => callbacks.delete(key));
    return () => {
      const frame = [...callbacks.values()];
      callbacks.clear();
      for (const run of frame) run();
      return frame.length;
    };
  }

  it("adds at most two new project swipe controls per frame without delaying unrelated rows", () => {
    const tick = frames();
    const activation = createSwipeRowActivation();
    const keys = ["a", "b", "c", "d", "e", "f", "g", "h"];
    activation.activate(["a"]);
    activation.activate([...keys, "pinned"], new Set(keys));
    expect(activation.isActive("pinned")).toBe(true);
    expect(keys.filter(activation.isActive)).toEqual(["a"]);
    for (const count of [3, 5, 7, 8]) {
      expect(tick()).toBe(1);
      expect(keys.filter(activation.isActive)).toEqual(keys.slice(0, count));
    }
    expect(tick()).toBe(0);
  });

  it("pauses work during a press and discards collapsed, recycled and unmounted rows", () => {
    const tick = frames();
    const activation = createSwipeRowActivation();
    const old = ["a", "b", "c", "d"];
    activation.activate(old, new Set(old));
    tick();
    activation.trackTouches(["1"], ["1"]);
    tick();
    expect(old.filter(activation.isActive)).toEqual(["a", "b"]);
    activation.activate(["next"], new Set(["next"]));
    expect(tick()).toBe(0);
    activation.trackTouches([], []);
    expect(old.filter(activation.isActive)).toEqual([]);
    tick();
    expect(activation.isActive("next")).toBe(true);
    activation.activate(old, new Set(old));
    activation.activate([]);
    expect(tick()).toBe(0);
    activation.activate(old, new Set(old));
    activation.cancelPending();
    expect(tick()).toBe(0);
    expect(old.filter(activation.isActive)).toEqual([]);
  });

  it("defers changes while a finger is on the list so a press is never remounted", () => {
    const activation = createSwipeRowActivation();
    activation.activate(["a"]);

    activation.trackTouches(["1"], ["1"]);
    activation.activate(["b"]);
    activation.activate(["c"]);
    expect(activation.isActive("a")).toBe(true);
    expect(activation.isActive("c")).toBe(false);

    activation.trackTouches([], []);
    expect(activation.isActive("a")).toBe(false);
    expect(activation.isActive("b")).toBe(false);
    expect(activation.isActive("c")).toBe(true);
  });

  it("ignores fingers that did not start on the list", () => {
    const activation = createSwipeRowActivation();
    activation.trackTouches(["1"], ["1", "2"]);
    activation.activate(["a"]);

    activation.trackTouches([], ["2"]);
    expect(activation.isActive("a")).toBe(true);
  });

  it("drops a list finger whose end event never arrived", () => {
    const activation = createSwipeRowActivation();
    activation.trackTouches(["1"], ["1"]);
    activation.activate(["a"]);

    activation.trackTouches(["2"], ["2"]);
    activation.trackTouches([], []);
    expect(activation.isActive("a")).toBe(true);
  });
});
