// What ios/vpn/vpn.go exports. Strings that come back are the caller's to free.
#ifndef VALERIE_VPN_H
#define VALERIE_VPN_H

typedef void (*vpn_save)(const char *_Nonnull state);

extern char *_Nullable VPNStart(const char *_Nonnull dir, const char *_Nonnull name, const char *_Nonnull control, const char *_Nonnull state, vpn_save _Nullable save);
extern char *_Nonnull VPNState(void);
extern int VPNProxy(const char *_Nonnull user, const char *_Nonnull pass);
extern char *_Nullable VPNLogout(void);
extern void VPNStop(void);

#endif
