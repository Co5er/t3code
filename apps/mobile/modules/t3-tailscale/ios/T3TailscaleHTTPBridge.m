#import "T3TailscaleBridge.h"
#import <React/RCTHTTPRequestHandler.h>

void T3TailscaleInstallHTTPInterceptor(T3TailscaleRequestRewriteBlock _Nullable block) {
  if (block == nil) {
    RCTSetCustomHTTPRequestInterceptor(nil);
    return;
  }
  RCTSetCustomHTTPRequestInterceptor(^NSURLRequest *_Nullable(NSURLRequest *_Nonnull request) {
    return block(request);
  });
}
