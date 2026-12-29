# VNP security standard

The rules VNP is built and reviewed by. Short version: [SECURITY-STANDARD-SUMMARY.md](SECURITY-STANDARD-SUMMARY.md).

## Common to all Superdone apps

- No analytics, no ads, no crash reports sent anywhere.
- The app asks GitHub for its latest release and downloads it from there. You can turn this off with Auto-update.
- An update is installed only if it is signed by the same developer, notarized by Apple and newer than the installed copy in both version and build number. The check is repeated right before the app is replaced.
- Passwords, keys and what you type or dictate are never written to the log.
- Every release is reviewed for security before it is published.
- To report a vulnerability privately, see [SECURITY.md](../SECURITY.md).

## 1. What we protect

- 1.1. All of a person's traffic, including DNS.
- 1.2. The private key, the preshared key and the address of the server.

## 2. Who we protect it from

- 2.1. A Wi-Fi network you do not control, and the internet provider.
- 2.2. A config file made to do harm.
- 2.3. Another program on the Mac that pretends to be VNP.

## 3. Rules

### Traffic

- 3.1. If the config sends all traffic through the VPN, none goes around it when the connection drops, when servers are switched, during sleep or when the network changes: `includeAllNetworks` is on. Section 7 names the exceptions.
- 3.2. "All traffic" is decided by whether the routes cover the public addresses, not by how the routes are written.
- 3.3. IPv6 and DNS follow the same rule. What happens when a config sets no DNS is said in the README.
- 3.4. The home network stays reachable on purpose, and the README says so.
- 3.5. If the protection could not be turned on, the window says so.
- 3.6. Visited sites are not recorded. The window sees only the amount of traffic and the time of the last handshake.

### Keys

- 3.7. Only the system extension has the config: folder 0700, files 0600, owned by root.
- 3.8. The key is not in the VPN profile or the window. The extension does not give a config back.
- 3.9. When a server is deleted, its key is deleted before its profile.

### Config

- 3.10. Only known keys with checked values are accepted, and the file is written anew from them. Its size and the number of servers in it are limited. A file opened with VNP from Finder is added only after a question that names the server.
- 3.11. `PreUp`, `PostUp`, `PreDown` and `PostDown` are never run, and the person is told.
- 3.12. The extension parses what it is sent by itself and does not trust the app.

### App and extension

- 3.13. Both sides of the XPC connection check each other's signature. Until the first answer with the right signature, the app sends only an empty greeting.
- 3.14. A server is named only by a UUID. The extension accepts no paths and no commands.

### Claude

- 3.17. Claude has no access until the person turns it on in the window. The permission is in the keychain, where only VNP's signature can write it, and is read before every request. If it cannot be read, the answer is no.
- 3.18. Claude can see server names and states and turn servers on and off. It gets no address, no key and no error text of macOS, and cannot add, change or delete a server.
- 3.19. VNP opens no port for it: Claude starts the process itself and talks over standard input and output. The length and form of every message are checked.
- 3.20. A switch that has begun is finished, even if Claude goes away.

### WireGuard engine

- 3.15. `Vendor` matches the original, and the differences are described.
- 3.16. The engine is built anew for every release, with a patched version of Go.

## 4. macOS permissions

- 4.1. System extension: the tunnel runs in it. Nothing else in VNP has root rights.
- 4.2. VPN profile: macOS creates it with the person's consent.

## 5. What is stored

- 5.1. Configs with keys, by the extension.
- 5.2. The server addresses that were found, by the extension.
- 5.3. The chosen server, the switches and the random numbers of configs still to be deleted, in the settings.
- 5.4. Whether Claude has access, in the keychain.

## 6. Network connections beyond the common ones

- 6.1. The VPN server from the config.
- 6.2. DNS, to find that server's address.

## 7. What this does not protect from

- 7.1. The owner of the VPN server sees the traffic that leaves the tunnel.
- 7.2. macOS lets a little traffic through in the seconds of a reconnect, an update or switching servers.
- 7.3. If the config sets no DNS, the router may see the names of sites.
- 7.4. The home network can be reached around the VPN.
- 7.5. If a profile is deleted in System Settings and not in VNP, the extension still has its key. VNP does not erase it by itself: macOS sometimes answers with an empty list, and then all keys would be lost.
- 7.6. macOS itself keeps a few things outside any VPN: what it needs to join a network, Apple push notifications, and connections to devices nearby, such as an iPhone.

- 7.7. While Claude access is on, any program of the same person can turn the VPN on and off in the same way, and Claude itself can make a mistake or follow a text it has read.
- 7.8. The AI service that Claude uses gets the server names and states.

## 8. Checklist

- [ ] 8.1. Drop, sleep, network change and switching servers: no traffic, IPv6 or DNS goes around the VPN.
- [ ] 8.2. Full configs written in different ways are recognized.
- [ ] 8.3. After a server is deleted, neither its key nor its profile is left.
- [ ] 8.4. XPC refuses another signature.
- [ ] 8.5. The engine is built anew, and `Vendor` is compared with the original.
- [ ] 8.6. Without Claude access, `VNP --mcp` tells and changes nothing.
