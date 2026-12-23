#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>

/*
 * Go 1.27's crypto/x509/internal/macos calls SecTrustCopyCertificateChain,
 * which was introduced in iOS 15.0. Our iOS 14 build script overlays Go's
 * cgo_import_dynamic for that single symbol to statically bind to
 * x509_SecTrustCopyCertificateChain, implemented here with a runtime
 * availability check so iOS 15+ uses the native API and iOS 14 falls back
 * cleanly to SecTrustGetCertificateCount / SecTrustGetCertificateAtIndex.
 */
CFArrayRef x509_SecTrustCopyCertificateChain(SecTrustRef trust) {
  if (!trust) {
    return NULL;
  }
  if (__builtin_available(iOS 15.0, *)) {
    return SecTrustCopyCertificateChain(trust);
  }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  CFIndex count = SecTrustGetCertificateCount(trust);
  if (count <= 0) {
    return NULL;
  }
  CFMutableArrayRef array =
      CFArrayCreateMutable(kCFAllocatorDefault, count, &kCFTypeArrayCallBacks);
  if (!array) {
    return NULL;
  }
  for (CFIndex i = 0; i < count; i++) {
    SecCertificateRef cert = SecTrustGetCertificateAtIndex(trust, i);
    if (cert) {
      CFArrayAppendValue(array, cert);
    }
  }
#pragma clang diagnostic pop
  return array;
}
