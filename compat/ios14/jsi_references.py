"""Use borrowed C++ pointers instead of Swift foreign reference metadata (iOS 16.4)."""
import re


# JSI's native methods receive IRuntime&. Swift imports the argument as inout
# once the reference annotations are gone. Only change the C++ call boundary,
# never the Swift helpers that pass the borrowed pointer between themselves.
BORROW = re.compile(
    r"((?:\bexpo\.[\w.]+|\bfacebook\.jsi\.[\w.]+|"
    r"\.(?:getArray|getArrayBuffer|getBigInt|getFunction|getInt64|getObject|getProperty|"
    r"getPropertyAsObject|getPropertyNames|getPrototype|getString|getSymbol|getUint64|"
    r"getValueAtIndex|deleteProperty|hasProperty|instanceOf|isArray|isArrayBuffer|"
    r"isFunction|isInt64|isUint64|lock|setPrototype|size|toString|utf8))\(\s*)"
    r"(jsiRuntime|iRuntime|runtime\.pointee|self\.runtime|runtime|pointee)(?=\s*[,)])"
)


def adapt_reference_types(apple, changes):
    sources = apple / "Sources/ExpoModulesJSI"
    headers = apple / "Sources/ExpoModulesJSI-Cxx/include"
    runtime = sources / "Runtime"

    def read(path):
        return changes[path] if path in changes else path.read_text(encoding="utf-8")

    def edit(path, before, after, count=1):
        source = read(path)
        if source.count(before) != count:
            raise ValueError(f"Review {path.name} around {before[:75]}")
        changes[path] = source.replace(before, after)

    notes = apple / "APINotes/jsi.apinotes"
    if read(notes).count("SwiftImportAs: reference") != 3:
        raise ValueError("Review Expo's runtime imports")
    changes[notes] = "---\nName: jsi\n"
    for name in ("RetainedSwiftPointer", "HostFunctionClosure"):
        edit(headers / f"{name}.h", "} SWIFT_IMMORTAL_REFERENCE;", "};")

    # Keep the virtual dispatch and Runtime -> IRuntime pointer adjustment in
    # C++. The host owns adopted runtimes; only the standalone owner destroys
    # one. createHostFunction takes ownership via its existing shared_ptr.
    edit(headers / "JSIUtils.h", """inline jsi::IRuntime &iruntime(jsi::Runtime &runtime) noexcept {
  return runtime;
}""", """inline jsi::IRuntime *iruntime(jsi::Runtime *runtime) noexcept {
  return runtime;
}

inline jsi::Object relayGlobal(jsi::IRuntime *runtime) {
  return runtime->global();
}

inline HostFunctionClosure *relayHostClosure(RetainedSwiftPointer::Context context,
    HostFunctionClosure::Closure call, RetainedSwiftPointer::Deallocator release) {
  return new HostFunctionClosure(context, call, release);
}""")
    edit(headers / "HermesRuntime.h", "destroyRuntime(jsi::Runtime &runtime) {\n  delete &runtime;",
         "destroyRuntime(jsi::Runtime *runtime) {\n  delete runtime;")
    engine = runtime / "JavaScriptRuntime.swift"
    edit(engine, "unsafeBitCast(unsafePointer, to: facebook.jsi.Runtime.self)",
         "unsafePointer.assumingMemoryBound(to: facebook.jsi.Runtime.self)", 2)
    for annotation, count in [("<facebook.jsi.Runtime>", 2), ("", 1)]:
        edit(engine, f"Unmanaged{annotation}.passUnretained(runtimePointee).toOpaque()",
             "UnsafeMutableRawPointer(runtimePointee)", count)
    edit(engine, "pointee.global()", "expo.relayGlobal(pointee)")
    edit(engine, ") -> expo.HostFunctionClosure {", ") -> UnsafeMutablePointer<expo.HostFunctionClosure> {")
    edit(engine, "return expo.HostFunctionClosure(context, call, deallocate)",
         "return expo.relayHostClosure(context, call, deallocate)")
    unowned = runtime / "Values/JavaScriptUnownedValue.swift"
    edit(unowned, "unsafeBitCast(rawRuntime, to: facebook.jsi.IRuntime.self)",
         "UnsafeMutableRawPointer(mutating: rawRuntime).assumingMemoryBound(to: facebook.jsi.IRuntime.self)")
    edit(unowned, "unsafeBitCast(runtime, to: UnsafeRawPointer.self)", "UnsafeRawPointer(runtime)")
    edit(unowned, "unsafeBitCast(runtime.pointee, to: UnsafeRawPointer.self)", "UnsafeRawPointer(runtime.pointee)")
    edit(runtime / "Values/JavaScriptValue+Slot.swift", "expo.emplaceStringFromUtf8(slot, iRuntime,",
         "expo.emplaceStringFromUtf8(slot, &iRuntime.pointee,")

    # Scheduler is already a Swift class shared by all values and callbacks.
    # Move the one +1 returned by create() into it and balance it in deinit.
    header = headers / "RuntimeScheduler.h"
    edit(header, "} SWIFT_SHARED_REFERENCE(retainRuntimeScheduler, releaseRuntimeScheduler);", "};")
    edit(header, "static RuntimeScheduler *create(", "static RuntimeScheduler *_Nonnull create(", 2)
    edit(header, "noexcept SWIFT_RETURNS_RETAINED {", "noexcept {", 2)
    scheduler = runtime / "JavaScriptRuntimeScheduler.swift"
    edit(scheduler, "pointee: expo.RuntimeScheduler", "pointee: UnsafeMutablePointer<expo.RuntimeScheduler>", 2)
    edit(scheduler, "    /// Whether the runtime may still be alive.",
         "    deinit { releaseRuntimeScheduler(pointee) }\n\n    /// Whether the runtime may still be alive.")
    for name, count in [("isRuntimeAlive", 1), ("markRuntimeGone", 1), ("supportsAsyncScheduling", 1), ("scheduleTask", 8)]:
        edit(scheduler, f"pointee.{name}(", f"pointee.pointee.{name}(", count)

    for path in sources.rglob("*.swift"):
        original = read(path)

        def borrow(match):
            call, argument = match.groups()
            if call.startswith(("expo.iruntime(", "expo.relayGlobal(")):
                return match[0]
            if argument == "pointee" and path != engine:
                return match[0]
            return f"{call}&{argument}.pointee"

        adapted = re.sub(r": facebook\.jsi\.(I?Runtime)\b(?!\.)", r": UnsafeMutablePointer<facebook.jsi.\1>", original)
        adapted = BORROW.sub(borrow, adapted)
        if original != adapted:
            changes[path] = adapted
