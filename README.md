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
- **Claude access.** Ask Claude to turn the VPN on or off. Off until you allow it.

That's all. One small window in the menu bar, and no other settings.

## Get started

1. [Download VNP](https://github.com/arkonelizarov/vnp/releases/latest/download/VNP.dmg), open it and drag VNP to Applications. Then open VNP from there.
2. When macOS asks, allow VNP in **System Settings → General → Login Items & Extensions → Network Extensions**.
3. Click **+**, choose your `.conf` file and allow the VPN.

You only do this once. VNP needs a Mac with Apple silicon and macOS 14 or later.

To remove VNP, right-click each server in VNP and delete it, then move VNP to the Trash. Your configs and keys go with the servers; only VNP's settings stay on the Mac. Turn off Claude access first, so that a VNP installed later starts without it.

## Use it with Claude

Claude on your Mac can turn the VPN on and off and see whether it is connected.

1. In VNP, turn on **Claude access**, the robot at the bottom of the window. **Show How** then opens [these steps on the site](https://superdone.co/vnp#claude).
2. Connect Claude Code with this command:

   ```bash
   claude mcp add --scope user vnp -- /Applications/VNP.app/Contents/MacOS/VNP --mcp
   ```

   For the Claude app, open **Settings → Desktop app → Extensions → Edit config**, add this next to what is already there, then quit Claude with ⌘Q and open it again:

   ```json
   { "mcpServers": { "vnp": { "command": "/Applications/VNP.app/Contents/MacOS/VNP", "args": ["--mcp"] } } }
   ```

3. Start a new session and say “turn on the VPN”.

Claude sees only the names of your servers and their state, and what it sees goes to the AI service it uses. It cannot see addresses or keys, nor add or delete a server. Claude can make a mistake or follow a text on some web page, so let it keep asking you before it turns the VPN off. While Claude access is on, other programs on your Mac can use it in the same way; turn it off when you do not need it.

After VNP has updated itself, connect it again to turn the VPN on from Claude: in the Claude app, quit with ⌘Q and open it again; in Claude Code, start a new session or use `/mcp`.

## Questions

**Do I need a VPN already?**
Yes. You need a `.conf` file from your VPN provider, your company or your own server. VNP is the app, not the server.

**What happens if the VPN drops?**
VNP reconnects by itself. If your server carries all your internet traffic, macOS also keeps it from going around the VPN while the server is on; your home network, such as a printer, still works, and macOS keeps Apple push notifications and connections to your devices nearby outside the VPN. A little traffic can slip past for a second or two while VNP reconnects or switches servers, and for a few seconds when it updates itself. If your config has no `DNS` line, your router may still see the names of the sites you open. Turn the server off to use the internet without the VPN.

**What does it cost?**
Nothing. There is no trial, no subscription and no account.

**What does it send?**
Your VPN traffic goes to your server. VNP also asks GitHub for new versions, unless you turn auto-update off. If you turn on Claude access, Claude gets the names of your servers and whether they are connected. VNP has no ads and no tracking. Every release passes its tests and a separate security review before it reaches you.

---

<sub>Based on [WireGuard](https://www.wireguard.com) · [Security](docs/SECURITY-STANDARD-SUMMARY.md) · [For developers](docs/DEVELOPMENT.md) · [MIT License](LICENSE) · WireGuard is a registered trademark of Jason A. Donenfeld. VNP is not affiliated with or endorsed by the WireGuard project.</sub>
