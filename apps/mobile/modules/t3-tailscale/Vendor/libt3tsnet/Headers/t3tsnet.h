#ifndef T3TSNET_H
#define T3TSNET_H

#ifdef __cplusplus
extern "C" {
#endif

extern char *T3TsnetStart(
    const char *stateDir,
    const char *hostname,
    const char *authKey,
    const char *defaultIfName);
extern void T3TsnetStop(void);
extern char *T3TsnetLogout(void);
extern char *T3TsnetGetStatusJSON(void);
extern void T3TsnetSetDefaultInterface(const char *ifName);
extern char *T3TsnetPingJSON(const char *hostOrIP);
extern void T3TsnetFreeString(char *s);

#ifdef __cplusplus
}
#endif

#endif /* T3TSNET_H */
