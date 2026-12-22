# A VPN for each space (iPhone app)

Status: ZeroTier inside Valerie was dropped on 2026-12-22 (owner). The test worked, but Valerie joins as a new device, and
the owner doesn't want to add one to a work network. Tailscale is next if the owner confirms it; nothing is built.
The ZeroTier notes below are kept only so that nobody repeats the test.

## Why

Work pages live on a private network. Today that means opening the VPN's own app before using the work space and again
after. Swiping to the space should be enough.

## What people get

- Each space has a **VPN** setting: off (the default), Tailscale or WireGuard.
- Swiping in connects. Swiping out disconnects after about 30 seconds, so a quick swipe away and back doesn't reconnect.
- A small dot shows when it's ready.
- A page that needs the VPN shows an error when it can't connect. It never tries the normal internet instead.
- Only pages in Valerie use it. Other apps and other spaces don't.
- Keys stay in the device's keychain and don't sync, so each device is set up once.
- Spaces that share a profile share its connection. Valerie says so when their settings conflict.

Not included: company VPNs such as Cisco AnyConnect, OpenVPN, ExpressVPN (no setup file found), covering other apps.

## Approaches

1. **The network inside Valerie, per profile (picked).** No app switching, no Apple VPN permission, nothing else on the
   phone changes. Only covers Valerie.
2. Apple Shortcuts switching the real VPN. Quick to build, but iOS shows the Shortcuts app on every swipe. The only
   one that uses the ZeroTier app's existing device. iOS lets an app control only VPNs that it created, so there is no direct way.
3. Valerie as a full VPN app. Covers the whole phone, but is a second VPN client with Apple's extra permissions.

## How it works

The VPN library runs in the app and keeps its own network stack. A SOCKS5 proxy on 127.0.0.1 with a random password for
each launch joins it to WebKit through `WKWebsiteDataStore.proxyConfigurations` (iOS 17), set on the profile's store in
`Engine.store(profile:)` with `allowFailover = false`.

- ZeroTier (dropped): `libzt` (C++, about 1 MB in the app). Its licenses turned into Apache 2.0 on 2025-01-01 and 2026-01-01.
- Tailscale: `libtailscale` / TailscaleKit (BSD-3), which already has such a proxy.
- WireGuard: `wireguard-go` with its netstack (MIT), from an imported `.conf`. NordVPN, Proton VPN, Surfshark and Mullvad
  offer these files. Two Go libraries in one app must be built as one.

Order: Tailscale with the setting, then WireGuard.

## What the ZeroTier test showed (2026-12-22)

One Mac served a page on an ad-hoc ZeroTier network and a WKWebView on another loaded it through the proxy.

- The page and its 60 scripts loaded. A public site loaded through the proxy too. A wrong password was refused.
- 20 MB took 7.6 s over the local network (about 22 Mbit/s). Peak memory was 78 MB with the web view.
- The library builds with Xcode 27.2 for macOS and iOS 17 with no source changes, and links into an iOS binary.

Three things a ZeroTier version would need:

- **Keep one UDP port for each device.** With a random port at each start, the other side answers the old one, and
  reconnecting took 18 to 47 seconds. With a saved port, 16 of 16 starts reached the server in about 2.5 seconds.
- **Check more often while offline.** `Node::processBackgroundTasks` only looks every 5 s; use 500 ms until `_online`.
- **`NodeService::join` must return an error while `_node` is null.** Joining right after `zts_node_start` crashed.

## Still open

- ZeroTier only, routes through a gateway: `VirtualTap.cpp` gives every interface 127.0.0.1 as its gateway, so `libzt` can't reach
  networks behind another member. Needs a patch if the network has such routes.
- Names: which DNS server answers for private names (the proxy gets names, not addresses, from WebKit).
- Public sites in a space with a VPN: ZeroTier and Tailscale normally send only private addresses through the network.
  Proposal: the same here, and everything through it for WireGuard files that say so (`AllowedIPs = 0.0.0.0/0`).
- After iOS suspends the app the loopback socket can die; the proxy must be checked and reopened on return.
- WebRTC doesn't use the proxy.
