#pragma once
#ifdef __cplusplus
#include "JSIUtils.h"
#include "HermesRuntime.h"
#include "HostObject.h"
#include "RuntimeScheduler.h"
#include "TypedArray.h"
#include "Microtasks.h"

// Swift 6 cannot import abstract C++ runtimes as value types. Keep the
// upcast, virtual calls, and ownership of JSI objects here. Both pointers
// round-trip at their original static type, even with multiple inheritance.
#pragma clang assume_nonnull begin
namespace relay {
inline jsi::IRuntime &runtime(void *raw) { return *static_cast<jsi::IRuntime *>(raw); }
inline void *interfaceOf(void *engine) {
  return static_cast<jsi::IRuntime *>(static_cast<jsi::Runtime *>(engine));
}
inline void *createEngine() { return expo::createHermesRuntime(); }
inline void destroyEngine(void *engine) { expo::destroyRuntime(*static_cast<jsi::Runtime *>(engine)); }
inline jsi::Object globalObject(void *raw) { return runtime(raw).global(); }
inline void *closure(expo::RetainedSwiftPointer::Context context,
                     expo::HostFunctionClosure::Closure call,
                     expo::RetainedSwiftPointer::Deallocator release) {
  // createHostFunction transfers this allocation to its shared_ptr.
  return new expo::HostFunctionClosure(context, call, release);
}
inline jsi::Object hostObject(void *raw, expo::HostObjectCallbacks callbacks) {
  return expo::HostObject::makeObject(runtime(raw), std::move(callbacks));
}
inline void setError(void *raw, const std::string &message) {
  expo::CppError::setCurrent(runtime(raw), message);
}

// Swift holds a value with ordinary C++ copy/destruction semantics. Each
// copy retains the scheduler. The last copy releases its original +1.
class Scheduler {
  expo::RuntimeScheduler *impl;
  explicit Scheduler(expo::RuntimeScheduler *owned) : impl(owned) {}
public:
  using ScheduleFn = void (*)(void *, int, void (^)());
  static Scheduler create() { return Scheduler(expo::RuntimeScheduler::create()); }
  static Scheduler create(void *owner, ScheduleFn fn) {
    return Scheduler(expo::RuntimeScheduler::create(owner, fn));
  }
  Scheduler(const Scheduler &other) : impl(other.impl) { impl->retain(); }
  Scheduler &operator=(const Scheduler &other) {
    other.impl->retain();
    impl->release();
    impl = other.impl;
    return *this;
  }
  ~Scheduler() { impl->release(); }
  bool isRuntimeAlive() const { return impl->isRuntimeAlive(); }
  void markRuntimeGone() const { impl->markRuntimeGone(); }
  bool supportsAsyncScheduling() const { return impl->supportsAsyncScheduling(); }
  void scheduleTask(int priority, void (^callback)()) const {
    impl->scheduleTask(static_cast<expo::RuntimeScheduler::Priority>(priority), callback);
  }
};

inline jsi::Object newObject(void *p) { return jsi::Object(runtime(p)); }
inline jsi::Array newArray(void *p, size_t n) { return jsi::Array(runtime(p), n); }
inline jsi::WeakObject newWeakObject(void *p, const jsi::Object &o) { return jsi::WeakObject(runtime(p), o); }
inline jsi::JSError newJSError(void *p, const char *message) { return jsi::JSError(runtime(p), message); }
inline jsi::BigInt fromInt64(void *p, int64_t n) { return jsi::BigInt::fromInt64(runtime(p), n); }
inline jsi::BigInt fromUint64(void *p, uint64_t n) { return jsi::BigInt::fromUint64(runtime(p), n); }
inline jsi::PropNameID forUtf8(void *p, const uint8_t *s, size_t n) { return jsi::PropNameID::forUtf8(runtime(p), s, n); }
inline jsi::PropNameID forUtf8(void *p, const std::string &s) { return jsi::PropNameID::forUtf8(runtime(p), s); }
inline jsi::PropNameID forSymbol(void *p, const jsi::Symbol &s) { return jsi::PropNameID::forSymbol(runtime(p), s); }

#define RELAY_COPY_VALUE(T) \
  inline jsi::Value newValue(void *p, const jsi::T &value) { return jsi::Value(runtime(p), value); }
RELAY_COPY_VALUE(Value)
RELAY_COPY_VALUE(Object)
RELAY_COPY_VALUE(Array)
RELAY_COPY_VALUE(ArrayBuffer)
RELAY_COPY_VALUE(Function)
RELAY_COPY_VALUE(Symbol)
RELAY_COPY_VALUE(BigInt)
RELAY_COPY_VALUE(String)
#undef RELAY_COPY_VALUE

#define RELAY_EQUALS(T) \
  inline bool strictEquals(void *p, const jsi::T &a, const jsi::T &b) { return jsi::T::strictEquals(runtime(p), a, b); }
RELAY_EQUALS(Value)
RELAY_EQUALS(Symbol)
RELAY_EQUALS(BigInt)
#undef RELAY_EQUALS
} // namespace relay
#pragma clang assume_nonnull end
#endif
