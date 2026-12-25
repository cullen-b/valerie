# VPNs in the iPhone app

Status: built on 2026-12-22. Tailscale runs inside Valerie; every other VPN app is switched with Apple Shortcuts.
ZeroTier inside Valerie was tested and dropped (owner): it joins as a new device, which the owner doesn't want on a work network.

## Why

Private pages need a VPN. Before, that meant opening the VPN's own app before and after. Opening the page should be enough.

## What people get

- **Tailscale** (Settings, VPN): sign in once. After that, opening an address on your tailnet connects by itself, and Valerie disconnects
  10 minutes after the last such page left the screen. Only Tailscale addresses go through it; other apps don't.
- **Any other VPN app**: a space can name two shortcuts made with the "Set VPN" action. A Turn On VPN button on a page that
  doesn't load runs one (`shortcut_when: open` runs it as you open any page), and the other runs 2 seconds after you leave the space. iOS shows the Shortcuts app for a moment each time.
- All of it is configurable: `mobile.vpn` in `config/default.yaml`, also for one space through its `settings`. Choices made on
  the phone go before the file and stay on that phone.
- Before you've signed in to Tailscale in Valerie, nothing changes, so the Tailscale app keeps working as it did.

## Approaches

1. **Tailscale in the app, for Valerie's pages only (picked).** No app switching and no VPN permission from Apple.
2. **Apple Shortcuts for the rest (picked).** iOS lets an app control only VPNs that it created, so this is the only way to
   switch another app's VPN. It keeps that app's existing device.
3. Valerie as a full VPN app. Covers the whole phone, but it's a second VPN client with Apple's extra permissions.

WireGuard files inside Valerie (`wireguard-go`) could come later. Two Go libraries in one app must be built as one.

## How it works

- `ios/vpn/vpn.go` wraps Tailscale's `tsnet`. `ios/scripts/build-vpn.sh` builds it into `ValerieVPN.xcframework`, which isn't in the repo;
  the scripts that build the app run it first, and it keeps its result until `ios/vpn` changes.
- It opens a SOCKS5 proxy on 127.0.0.1 with a random password for each launch. `WKWebsiteDataStore.proxyConfigurations` sends the
  tailnet's names there (`matchDomains`), never around it (`allowFailover = false`). WebKit takes no address ranges, so an
  address behind a subnet router is added when you go to it.
- The page waits in `decidePolicyFor` until Tailscale is connected, for 15 seconds at most.
- Keys are in the keychain on this device only. Tailscale's log upload is off.
- iOS closes sockets of a suspended app: after a short absence the proxy opens anew, after 20 seconds Tailscale restarts.
- Shortcuts come back through `valerie-app://vpn/…` with a key for each launch, so a website can't pretend to be one.

## Checked

`VPNTests` on an iPhone 17e simulator with `ios/vpn/testnet`, a tailnet without an account: sign in from a page that failed, a
link that connects by itself after a restart, coming back after 30 seconds, disconnecting, and a shortcut with a wrong name.

Not checked: a real Tailscale account, a real iPhone, a real "Set VPN" shortcut, subnet routers. WebRTC doesn't use the proxy.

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
