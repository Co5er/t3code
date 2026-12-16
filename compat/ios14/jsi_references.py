"""Bridge Expo 58's borrowed JSI references without changing public Swift or RN APIs."""
from pathlib import Path
import re


# The SDK imports these const member functions when IRuntime is a Swift
# foreign reference. Generate matching extensions using the same C++ calls
# for iOS 14. Neither the RN classes nor their virtual tables are modified.
MEMBERS = {
    "Value": [
        ("getObject", "Object"), ("getBigInt", "BigInt"), ("getString", "String"),
        ("getSymbol", "Symbol"), ("toString", "String"),
    ],
    "Object": [
        ("isArray", "bool"), ("isArrayBuffer", "bool"), ("isFunction", "bool"),
        ("getArray", "Array"), ("getArrayBuffer", "ArrayBuffer"), ("getFunction", "Function"),
        ("getPropertyNames", "Array"), ("getPrototype", "Value"), ("setPrototype", "void", "Value"),
        ("instanceOf", "bool", "Function"), ("getProperty", "Value", "PropNameID"),
        ("getProperty", "Value", "String"), ("hasProperty", "bool", "PropNameID"),
        ("deleteProperty", "void", "PropNameID"), ("getPropertyAsObject", "Object", "text"),
        ("getProperty", "Value", "text"),
    ],
    "Array": [("size", "size_t"), ("getValueAtIndex", "Value", "size_t")],
    "ArrayBuffer": [("getProperty", "Value", "text")],
    "WeakObject": [("lock", "Value")],
    "PropNameID": [("utf8", "std::string")],
    "Symbol": [("toString", "std::string")],
    "BigInt": [
        ("isInt64", "bool"), ("isUint64", "bool"), ("getInt64", "int64_t"),
        ("getUint64", "uint64_t"), ("toString", "String", "int"),
    ],
}
SCALARS = {
    "int": "Int32", "size_t": "Int", "int64_t": "Int64", "uint64_t": "UInt64",
    "std::string": "std.string", "bool": "Bool", "void": "Void", "text": "Swift.String",
}


def members():
    cpp = ["namespace relay {"]
    swift = ["internal import ExpoModulesJSI_Cxx", "internal import jsi", "import Foundation"]
    for owner, methods in MEMBERS.items():
        swift.append(f"extension facebook.jsi.{owner} {{")
        for method, result, *args in methods:
            func = f"{owner}_{method}"
            cpp_result = result if result in SCALARS else f"jsi::{result}"
            swift_result = SCALARS.get(result, f"facebook.jsi.{result}")
            signature = f"inline {cpp_result} {func}(void *raw, const jsi::{owner} &owner"
            declaration = f"  func {method}(_ raw: UnsafeMutableRawPointer"
            if args:
                arg = args[0]
                cpp_type = "const char *" if arg == "text" else arg if arg in SCALARS else f"const jsi::{arg} &"
                swift_type = SCALARS.get(arg, f"borrowing facebook.jsi.{arg}")
                signature += f", {cpp_type} value"
                declaration += f", _ value: {swift_type}"
            tail = ", value" if args else ""
            cpp.append(signature + f") {{ return owner.{method}(runtime(raw){tail}); }}")
            swift.append(declaration + f") -> {swift_result} {{ relay.{func}(raw, self{tail}) }}")
        swift.append("}")
    cpp.append("}")
    return "\n".join(cpp), "\n".join(swift) + "\n"


# Mirror Expo's free functions. Preserve original nullability and the native
# signatures of callback parameters, overloads and move-only value arguments.
FORWARD = re.compile(
    r"^((?:inline )?(?:const )?[\w:]+ (?:\*(?:_Nullable )?)?)(\w+)"
    r"\(([^{};]*?jsi::IRuntime &runtime[^{};]*?)\)\s*(?:noexcept\s*)?[{;]", re.M
)


def overloads(header):
    declarations = []
    # RN macOS 0.81 has a separate property lookup shim, absent on iPhone.
    header = re.sub(r"^#if TARGET_OS_OSX\n.*?^#endif\b", "", header, flags=re.M | re.S)
    for result, name, params in FORWARD.findall(header):
        arguments = []
        for arg in re.split(r",\s*(?![^(]*\))", params.strip()):
            callback = re.search(r"\(\*\s*(?:_Nonnull )?(\w+)\)", arg)
            variable = callback[1] if callback else re.search(r"(\w+)$", arg.strip())[1]
            if variable == "runtime":
                variable = "relay::runtime(raw)"
            elif arg == "jsi::Value value":
                variable = "std::move(value)"
            elif arg == "HostFunctionClosure *closure":
                variable = "static_cast<HostFunctionClosure *>(closure)"
            arguments.append(variable)
        result = result.removeprefix("inline ")
        params = params.replace("jsi::IRuntime &runtime", "void *raw")
        params = params.replace("HostFunctionClosure *closure", "void *closure")
        declarations.append(f"inline {result}{name}({params}) {{ return ::expo::{name}({', '.join(arguments)}); }}")
    return declarations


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
    scheduler_header = headers / "RuntimeScheduler.h"
    edit(scheduler_header, "} SWIFT_SHARED_REFERENCE(retainRuntimeScheduler, releaseRuntimeScheduler);", "};")
    edit(scheduler_header, "noexcept SWIFT_RETURNS_RETAINED {", "noexcept {", 2)

    bridge = "RelayJSIBridge.h"
    cpp, swift = members()
    forwarders = []
    for file in ("JSIUtils.h", "TypedArray.h", "Microtasks.h"):
        forwarders.extend(overloads(read(headers / file)))
    if len(forwarders) != 47:
        raise ValueError("Review Expo's JSI runtime parameters")
    changes[headers / bridge] = "\n".join([
        read(Path(__file__).with_name(bridge)), "#ifdef __cplusplus", "#pragma clang assume_nonnull begin",
        cpp, "namespace expo {", *forwarders, "}", "#pragma clang assume_nonnull end", "#endif", "",
    ])
    changes[sources / "RelayJSIMembers.swift"] = swift

    engine = runtime / "JavaScriptRuntime.swift"
    edit(engine, "unsafeBitCast(unsafePointer, to: facebook.jsi.Runtime.self)", "unsafePointer", 2)
    for annotation, count in [("<facebook.jsi.Runtime>", 2), ("", 1)]:
        edit(engine, f"Unmanaged{annotation}.passUnretained(runtimePointee).toOpaque()", "runtimePointee", count)
    edit(engine, "expo.iruntime(runtime)", "relay.interfaceOf(runtime)", 4)
    edit(engine, "pointee.global()", "relay.globalObject(pointee)")
    edit(engine, "expo.createHermesRuntime()", "relay.createEngine()")
    edit(engine, "expo.destroyRuntime(runtimePointee)", "relay.destroyEngine(runtimePointee)")
    edit(engine, "expo.HostObject.makeObject(", "relay.hostObject(")
    edit(engine, ") -> expo.HostFunctionClosure {", ") -> UnsafeMutableRawPointer {")
    edit(engine, "return expo.HostFunctionClosure(context, call, deallocate)",
         "return relay.closure(context, call, deallocate)")
    edit(sources / "Utilities/ErrorHandling.swift", "expo.CppError.setCurrent(runtime.pointee,",
         "relay.setError(runtime.pointee,")
    unowned = runtime / "Values/JavaScriptUnownedValue.swift"
    edit(unowned, "unsafeBitCast(rawRuntime, to: facebook.jsi.IRuntime.self)",
         "UnsafeMutableRawPointer(mutating: rawRuntime)")
    edit(unowned, "unsafeBitCast(runtime, to: UnsafeRawPointer.self)", "UnsafeRawPointer(runtime)")
    edit(unowned, "unsafeBitCast(runtime.pointee, to: UnsafeRawPointer.self)", "UnsafeRawPointer(runtime.pointee)")

    scheduler = runtime / "JavaScriptRuntimeScheduler.swift"
    edit(scheduler, "expo.RuntimeScheduler.Priority(rawValue: priority.rawValue) ?? .NormalPriority",
         "priority.rawValue", 2)
    edit(scheduler, "pointee.scheduleTask(.ImmediatePriority)", "pointee.scheduleTask(1)", 6)
    edit(scheduler, "pointee: expo.RuntimeScheduler", "pointee: relay.Scheduler", 2)
    edit(engine, "expo.RuntimeScheduler.create(", "relay.Scheduler.create(", 4)
    edit(engine, "expo.RuntimeScheduler.ScheduleFn.self", "relay.Scheduler.ScheduleFn.self")

    # Only substitute constructors that take the JSI runtime. The original
    # Value(Bool), Value(Double) and move constructors remain unmodified.
    constructor = re.compile(
        r"facebook\.jsi\.(Array|Object|Value|JSError|WeakObject)\("
        r"(?=\s*(?:jsiRuntime|runtime(?:\.pointee)?|pointee)\s*[,)])"
    )
    for path in sources.rglob("*.swift"):
        original = read(path)
        adapted = re.sub(r": facebook\.jsi\.I?Runtime\b", ": UnsafeMutableRawPointer", original)
        adapted = constructor.sub(r"relay.new\1(", adapted)
        adapted = re.sub(r"facebook\.jsi\.(?:Value|Symbol|BigInt|PropNameID)\."
                         r"(strictEquals|fromInt64|fromUint64|forUtf8|forSymbol)\(", r"relay.\1(", adapted)
        if "relay." in adapted and "import ExpoModulesJSI_Cxx" not in adapted:
            adapted = "internal import ExpoModulesJSI_Cxx\n" + adapted
        if original != adapted:
            changes[path] = adapted
