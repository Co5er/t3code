#ifndef T3_TAILSCALE_BRIDGE_H
#define T3_TAILSCALE_BRIDGE_H

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NSURLRequest *_Nullable (^T3TailscaleRequestRewriteBlock)(NSURLRequest *request);

FOUNDATION_EXPORT void T3TailscaleInstallHTTPInterceptor(
    T3TailscaleRequestRewriteBlock _Nullable block);

NS_ASSUME_NONNULL_END

#endif /* T3_TAILSCALE_BRIDGE_H */
