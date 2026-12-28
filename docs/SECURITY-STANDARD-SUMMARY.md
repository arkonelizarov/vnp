# Security in VNP

The short version. All the rules: [SECURITY-STANDARD.md](SECURITY-STANDARD.md).

## Common to all Superdone apps

- No analytics, no ads, no crash reports sent anywhere.
- The app asks GitHub for its latest release and downloads it from there. You can turn this off with Auto-update.
- An update is installed only if it is signed by the same developer, notarized by Apple and newer than the installed copy in both version and build number. The check is repeated right before the app is replaced.
- Passwords, keys and what you type or dictate are never written to the log.
- Every release is reviewed for security before it is published.
- To report a vulnerability privately, see [SECURITY.md](../SECURITY.md).

## 1. What we protect

- 1.1. Everything you do on the internet through the VPN.
- 1.2. The key and the address of your VPN server.

## 2. How it is protected

- 2.1. If all your internet goes through the VPN, nothing goes around it when the connection drops, during sleep or when the network changes. Section 6 names the exceptions.
- 2.2. If the protection did not turn on, VNP says so.
- 2.3. The key is kept where ordinary programs cannot look, and it is not shown in the window.
- 2.4. Someone else's config file cannot run a program on your Mac. If you open one from Finder, VNP asks before it adds the server.
- 2.5. Only the real VNP can talk to the protected part of VNP.
- 2.6. Claude can turn the VPN on and off only after you allow it in VNP's window. It never sees keys or addresses.

## 3. What is stored

- 3.1. VPN configs with their keys, in a closed system folder.
- 3.2. Delete a server in VNP, and its key is deleted with it.
- 3.3. The sites you open are not stored.
- 3.4. Whether Claude has access.

## 4. Permissions

- 4.1. System extension: the VPN runs in it.
- 4.2. VPN profile: macOS creates it with your consent.

## 5. Network connections

- 5.1. Your VPN server.
- 5.2. DNS, to find that server's address.

## 6. What this does not protect from

- 6.1. The owner of the VPN server sees where you connect.
- 6.2. If the config sets no DNS, your router may see the names of sites.
- 6.3. In the seconds of a reconnect, an update or switching servers, macOS may let a little data through.
- 6.4. A printer and other devices on your home network can be reached around the VPN. This is on purpose.
- 6.5. Delete servers in VNP. If you delete the profile in System Settings, the key stays on the Mac.
- 6.6. macOS itself keeps a few things outside the VPN: joining a network, Apple push notifications, and connections to your devices nearby, such as an iPhone.
- 6.7. While Claude access is on, other programs on your Mac can turn the VPN off in the same way, and the AI service that Claude uses sees the names of your servers.
