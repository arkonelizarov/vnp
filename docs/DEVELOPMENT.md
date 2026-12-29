# Development

## Build

You need Xcode, a paid Apple Developer account (for the VPN permission), and:

```bash
brew install go xcodegen
```

Create `Config/Local.xcconfig` with your team and your own bundle ID:

```
DEVELOPMENT_TEAM = ABCDE12345
VNP_BUNDLE_ID = com.example.vnp
VNP_UPDATE_REPOSITORY = your-name/your-repo
```

Leave `VNP_UPDATE_REPOSITORY` out to build without updates.

| Command | What it does |
| --- | --- |
| `scripts/build.sh --install` | Builds VNP and copies it to Applications. Xcode registers your Mac with your developer account. |
| `scripts/build.sh --test` | Runs the tests. With `TEST_RUNNER_VNP_ROUNDS=100` before it, those with random data run 100 times longer. `TEST_RUNNER_VNP_SEED=…` repeats a run that failed. |
| `scripts/build.sh --release` | Makes `build/VNP.dmg`, which people download, and `build/VNP.zip`, which VNP updates itself from. The app in both is the same, signed and notarized. Stops if `Config/Local.xcconfig` has no team or update repository. |

## Architecture

VNP is an app in the menu bar and a system extension. macOS itself does the rest.

```mermaid
flowchart LR
    Person --> App["VNP.app<br>the person's own rights"]
    App -- "configs, over XPC" --> Extension["Network extension<br>root, in a sandbox"]
    App -- "VPN profiles, on and off" --> macOS
    macOS -- "starts for each connection" --> Extension
    Extension -- WireGuard --> Server["VPN server"]
    App -- "new releases" --> GitHub
    Claude -- "starts it, talks over stdin and stdout" --> Mode["VNP --mcp<br>the person's own rights"]
    Mode -- "VPN profiles, on and off" --> macOS
    Mode -- "routes and server names, over XPC" --> Extension
```

**Parts.** The app and the extension know the core, and the core knows neither. WireGuard's Swift side uses the core too, to pick the right tunnel interface.

| Part | What it does |
| --- | --- |
| `Sources/VNP` | The icon, the window, installing the extension and updates |
| `Sources/VNP/MCPMode.swift` | The same program without an icon or a window, for Claude |
| `Sources/VNPTunnel` | The extension: keeps the configs and runs the tunnel |
| `Sources/VNPCore` | Everything that can be decided and tested without a window: configs, profiles, checks of a download |
| `Vendor/WireGuard` | WireGuard's engine in Go and its Swift side. Only the extension uses it |

**Processes.** The person or macOS at login starts the app. If it ends, the VPN goes on. macOS starts the extension, and starts it again
for the next connection if it ends. On-demand rules of the profile then reconnect a server that is on. The app has no root rights and asks the
extension for five things only: save or delete a config, whether it carries all traffic, its server names, and to remember their addresses.
While its window is open, it also asks the running tunnel, through macOS, for the amount of traffic and the last handshake.

Claude starts `VNP --mcp` for each of its sessions and ends it with the session. That process starts a second one, which does the work: Claude
Code ends its servers by force after half a second, and halfway through a switch no server would be on. The second one finishes what it has begun and ends
when its input or the first one is gone. Neither starts the app's model, so they install nothing and end no other copy. With any other argument next to
`--mcp`, VNP says so and ends.

**Data.**

| What | Where | Who reads it |
| --- | --- | --- |
| Configs with keys, `<UUID>.conf` in wg-quick format | `Configs` in the extension's container, folder 0700, files 0600, owned by root | The extension |
| Last known addresses, `<UUID>.addresses` in JSON | The same folder | The extension |
| VPN profiles: name, server address, UUID, whether it is on | macOS | The app, macOS |
| The chosen server, Auto-update, whether Auto-launch was set, whether the help about Claude was opened, random numbers of configs still to be deleted | The app's settings (`UserDefaults`) | The app |
| Whether Claude has access | The keychain, in the group of VNP's signature, on this Mac only | The app writes it, `VNP --mcp` reads it before every request |
| What went wrong. Names of servers and files are marked private | The system log | Administrators of the Mac |
| A download while it is checked, `VNP-update-<UUID>` | The person's temporary folder, removed after every check | The app |

A file is written aside and then put in place, so a failure leaves the old one. The configs are not copied to another Mac: add them there again.

**Network.** The app asks `github.com` for the latest release, downloads it from GitHub (which hands it out at `release-assets.githubusercontent.com`), and looks up server names before connecting. The
extension looks them up too and talks to the VPN server. Nothing else.

**From start to end.** The app opens, ends copies of itself that were opened before from another place, turns Auto-launch on the first time, installs its extension and loads the profiles. If a server should be on
and is not, it connects. Turning a server on checks its protection, looks it up, turns the others off and lets macOS start the tunnel.
The extension reads the config by its UUID and hands it to WireGuard. Quitting the app changes nothing about the VPN.

**Where data from others is checked.**

| From | Checked in |
| --- | --- |
| A config: a file, the clipboard or the app's call to the extension | `TunnelConfig.swift`, on both sides |
| Another program that calls the extension or poses as it | `ConfigClient.requirement` in `ConfigService.swift`: macOS checks the signature on both sides, and the app sends only an empty greeting before the first signed answer |
| Messages from Claude, or another program that starts `VNP --mcp` | `LineReader.swift` for the length, `MCPServer.swift` for the form, `ClaudeControl.swift` for the permission and the server's name |
| GitHub's answer | `Release.swift` |
| The download | `Unpack.swift`, then `Signature.swift` and the version, twice |
| Answers to name lookups | `ConfigStore.remember`: only real addresses of this config's own names |

**Decisions that are hard to undo.**

- A system extension and not an app extension: only that can be given to people outside the App Store with Developer ID. The price is one approval in System Settings.
- The extension keeps the configs, not the keychain: it runs as root and cannot read the person's keychain.
- WireGuard's own engine in Go and not a new one: it is proven, and cryptography is not ours to write.
- macOS routes, blocks and reconnects (`includeAllNetworks`, on-demand rules), not VNP: this also holds while VNP is closed or has crashed.
- Claude talks to a process that it starts itself, over standard input and output, and not to a port or the running app: nothing listens, and macOS stays the only place that knows which server is on. The app learns of changes from macOS.
- Claude's permission is in the keychain and not in the settings: any program could change those, but writing to VNP's keychain group takes VNP's signature.
- The name of the XPC service has the version and build number in it: during an update the old extension may still hold the old name. Up to 1.0.0 it had only the build number, so the version keeps the names apart now that build numbers 21 to 31 come round again.

## How it works

VNP uses the VPN support built into macOS (Network Extension) and WireGuard's own engine.

- macOS manages routes, DNS and auto-connect, so the VPN also works while VNP is closed.
- Configs contain private keys, so VNP's system extension keeps them in its own folder, readable by the system only.
- While a server that carries all traffic is on, macOS keeps other traffic from going around it. Name lookups are blocked
  too, so VNP looks the server up before connecting and remembers its last address. If the address changes while the server is
  on, turning it off and on finds the new one.
- `PreUp`, `PostUp`, `PreDown` and `PostDown` scripts are never run.
- A switch shows what the person wants, not how far the connection is, so a server that cannot connect can be turned off at any time.
- Opened straight from the disk image, VNP asks to be moved to Applications. It installs no extension and does not turn Auto-launch on by itself there. Turned on there by hand, it is set up anew at the first start from Applications.
- When another VPN app takes over, the switch goes off and VNP leaves it at that.
- When macOS hides the menu bar icon, opening VNP again shows its window in the top right corner of the main screen.
- The first server turns on by itself. If it carries all traffic and cannot be found, such as without internet, it is added switched off: macOS would block the lookup.
- A config opened with VNP from Finder is added only after a question. One chosen in VNP itself is added at once.
- AmneziaWG configs are not supported.

## Claude

`VNP --mcp` speaks the [Model Context Protocol](https://modelcontextprotocol.io) over standard input and output, one JSON message per line, version 2026-07-28 and, with
`initialize`, 2025-11-25 and 2025-06-18. There are three tools: `status`, `turn_on` and `turn_off`. They answer with server names and states, never with an address or an error text of macOS.

- Without Claude access every tool refuses and names no server.
- Access alone is not enough: Claude does not know of VNP until the person connects it. So while access is on, the window links to the instructions, `ClaudeHelp.page`, until the person has opened them. Installed copies keep that address, so it must go on working.
- A message may have 64 KB. Messages are dealt with one after the other. Up to 16 wait in memory, where Claude can still take them back, and the rest in the pipe.
- A switch that has begun is finished, also when Claude stops waiting (after 45 seconds it hears that the work goes on) or goes away.
- Whoever switches servers holds a lock on the app's program file: such a process, the window, and an update while it replaces the app. So they do not mix. The window waits no longer than 15 seconds for it.
- After an update an old process still answers `status` and `turn_off`, but not `turn_on`: the extension may refuse it, and the protection of a server could then not be checked.
- If a server cannot be turned on after VNP turned another one off for it, that one is turned on again.

## Updates

A minute after it opens, then every hour, and whenever auto-update is turned on, VNP asks GitHub for the latest release of
`VNP_UPDATE_REPOSITORY`. If it is newer, VNP downloads `VNP.zip`, unpacks it within limits of size and time and checks that it holds nothing but the app, and that the app is signed by the same team's
Developer ID, notarized by Apple, has the promised version and a higher build number than the installed copy. Anything else is ignored. VNP then waits until nothing is
connecting and its window is closed or has not been touched for five minutes, checks the download again, looks that no newer copy was installed meanwhile, swaps itself in
place, reopens without a window and makes sure that the new copy runs. A process for Claude does not count as one, although it has the same name.

## Releases

1. The version is written the way Apple writes it, `1.0.2 (12)`: the version (`MARKETING_VERSION`) and, in brackets, the build number (`CURRENT_PROJECT_VERSION`). VNP shows it like that, and the release on GitHub is called `VNP 1.0.2 (12)`.
2. The build number is the release's place among all VNP releases on GitHub, this one included: every release adds exactly 1, and the number is never reset, skipped or used twice. Releases up to 1.0.0 used other numbers inside the app; their titles on GitHub carry their place, 1 to 18, and the release after 1.0.0 is build 19. That is safe: those versions compare only the version, not the build number.
3. The version follows its meaning: the third number for fixes, the second for new features. A published release never changes; a fix comes out as a new version with a new build number.
4. The tag and the files have no brackets: tag `v1.0.2`, files `VNP.zip` and `VNP.dmg` from `scripts/build.sh --release`.

## Third-party work

- `Vendor/WireGuard`: [wireguard-apple](https://github.com/WireGuard/wireguard-apple), MIT, with [wireguard-go](https://git.zx2c4.com/wireguard-go/), MIT, and Go's own libraries, BSD. Licenses in `Sources/VNP/WireGuard-LICENSE.txt`
- `Sources/VNP/FooterIcons.swift`: icons from [Lucide](https://lucide.dev), ISC, license in `Sources/VNP/Lucide-LICENSE.txt`
