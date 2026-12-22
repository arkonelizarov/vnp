<div align="center">

<img src="docs/icon.png" width="128" alt="VNP icon">

# VNP

**The simplest VPN client in the world, for the Mac.**

Give it your config file, and it keeps you connected.

### [Download for Mac](https://github.com/arkonelizarov/vnp/releases/latest/download/VNP.dmg)

<img src="docs/screenshot.png" width="420" alt="The VNP window: connected to one of two servers, each with its own switch">

</div>

VNP is a free, open-source VPN client for the Mac. It lives in the menu bar and works with WireGuard `.conf` files.

## What it does

- **Import.** Add your `.conf` file.
- **Auto-launch.** VNP opens when you log in.
- **Auto-connect.** A server you turn on stays on, after drops, sleep and restarts.
- **Auto-update.** New versions install by themselves.

That's all. One small window in the menu bar, and no other settings.

## Get started

1. [Download VNP](https://github.com/arkonelizarov/vnp/releases/latest/download/VNP.dmg), open it and drag VNP to Applications. Then open VNP from there.
2. When macOS asks, allow VNP in **System Settings → General → Login Items & Extensions → Network Extensions**.
3. Click **+**, choose your `.conf` file and allow the VPN.

You only do this once. VNP needs a Mac with Apple silicon and macOS 14 or later.

To remove VNP, right-click each server in VNP and delete it, then move VNP to the Trash. Your configs and keys go with the servers; only VNP's settings stay on the Mac.

## Questions

**Do I need a VPN already?**
Yes. You need a `.conf` file from your VPN provider, your company or your own server. VNP is the app, not the server.

**What happens if the VPN drops?**
VNP reconnects by itself. If your server carries all your internet traffic, macOS also keeps it from going around the VPN while the server is on; your home network, such as a printer, still works, and macOS keeps Apple push notifications and connections to your devices nearby outside the VPN. A little traffic can slip past for a second or two while VNP reconnects or switches servers, and for a few seconds when it updates itself. If your config has no `DNS` line, your router may still see the names of the sites you open. Turn the server off to use the internet without the VPN.

**What does it cost?**
Nothing. There is no trial, no subscription and no account.

**What does it send?**
Your VPN traffic goes to your server. VNP also asks GitHub for new versions, unless you turn auto-update off. It has no ads and no tracking. Every release passes its tests and a separate security review before it reaches you.

---

<sub>Based on [WireGuard](https://www.wireguard.com) · [Security](docs/SECURITY-STANDARD-SUMMARY.md) · [For developers](docs/DEVELOPMENT.md) · [MIT License](LICENSE) · WireGuard is a registered trademark of Jason A. Donenfeld. VNP is not affiliated with or endorsed by the WireGuard project.</sub>
