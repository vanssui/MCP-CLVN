# MCP CLVN

**[Download for Mac · Apple Silicon · DMG](https://github.com/vanssui/MCP-CLVN/releases/download/v1.2.4/MCP-CLVN-1.2.4-macos-arm64.dmg)** · [SHA-256](https://github.com/vanssui/MCP-CLVN/releases/download/v1.2.4/SHA256SUMS.txt)

Free · No compilation required · [First connection](#first-connection)

> This build is not notarized. macOS may block first launch. [Apple guidance](https://support.apple.com/en-us/102445).

[Русский](README.md) · [Playwright Extension](https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm)

Connect Terminal and Chrome on your Mac to a chat. The network map shows each local service, proxy and tunnel. You can control each channel separately.

**Apple silicon · macOS 14+ · 1.2.4 preview**
Tested on a MacBook Air M2. Requires internet access, a chat workspace with custom MCP connections and permission to use OpenAI Secure MCP Tunnels. Browser control requires Google Chrome. No accounts or credentials are included.

![MCP CLVN · Network](assets/network.png)

**Optional auto-start.** After configuring both channels, open First Connection → step 7 → Enable auto-start. At your next macOS login, both tunnels, the browser service and proxy start in the background without the app window. macOS retries after an abnormal exit. Stop lasts until Start or the next login. To opt out, choose Disable auto-start at step 7 and log in again. The local terminal service and dashboard are separate. Upgrading from 1.2.3? Check step 7 without creating new keys. If disabled, check step 4 and macOS background permissions. AI assistants: ask the owner before enabling background access.

## Download and install

1. Open **Releases → 1.2.4 → Assets** on this project's GitHub page. Download **MCP-CLVN-1.2.4-macos-arm64.dmg**. Source code archives are for developers. If no DMG is listed yet, this build is not published.
2. Open the disk image, drag **MCP CLVN** to **Applications**, wait for the copy to finish and eject the image. No Xcode, Homebrew or command-line installation is required.
3. Launch from Applications. **This preview is locally signed, not notarized by Apple.** macOS may block it. Only if you trust the source and have verified the download, check System Settings → Privacy & Security after attempting to open it. If offered, use Open Anyway for MCP CLVN only. See [Apple's instructions](https://support.apple.com/en-us/102445).
4. Stop if macOS reports malware or damage, the checksum does not match, or your Mac does not allow launch. Do not disable system security. On managed devices, contact your administrator.

## Terminal or AI assistant

This downloads the app image, checks SHA-256 and opens it. It does not execute remote scripts. Stop if download or verification fails.

```sh
(
  set -eu
  cd "$(mktemp -d "$HOME/Downloads/CLVN.XXXXXX")"
  base='https://github.com/vanssui/MCP-CLVN/releases/download/v1.2.4/'
  dmg='MCP-CLVN-1.2.4-macos-arm64.dmg'
  curl --proto '=https' --proto-redir '=https' -fsSL "$base$dmg" -o "$dmg"
  curl --proto '=https' --proto-redir '=https' -fsSL "${base}SHA256SUMS.txt" -o SHA256SUMS.txt
  expected=$(awk -v file="$dmg" 'NF==2 && $2==file {print $1}' SHA256SUMS.txt)
  [ "${#expected}" = 64 ] && [ "$expected" = "$(shasum -a 256 "$dmg" | cut -d' ' -f1)" ] || { echo "SHA-256 mismatch"; exit 1; }
  open "$dmg"
)
```

Assistant prompt: “Open https://github.com/vanssui/MCP-CLVN, check my Mac and download the prebuilt DMG from Releases. Verify SHA-256. Do not compile, change credentials or disable security. Stop before granting permissions.”

## First connection

Choose **EN** in the top bar, then **Get started → Setup**. For offline help, use **… → User guide**.

1. Select the OpenAI Platform organization that owns your tunnels and the ChatGPT workspace where they should appear. A subscription alone does not grant these permissions.
2. Import two distinct tunnel IDs for Terminal and Playwright, or create them in Setup. A runtime API key authorizes use. An admin key is only for administrative tasks, never a replacement runtime key. Keep secrets out of chat. Follow the local services step.
3. Install [Playwright Extension](https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm) in the intended Chrome profile. Review the requested access. In Manage clients, copy PLAYWRIGHT_MCP_EXTENSION_TOKEN to the secure Google Chrome field in Setup. Verify and enable background mode. Reuse an existing connection if present. Start Terminal MCP and Playwright. The proxy is bundled. Do not expose local ports.
4. On the ChatGPT step, open Plugins and add a custom MCP server. Choose Tunnel, select the terminal ID, and confirm. Repeat for the browser ID. Select the tools in chat.
5. Send the following prompts separately and verify a real tool call for each.

> Use Terminal to run only echo 'CLVN OK' and show the result.

> Use Playwright to open https://example.com in a new tab and report the page title.

Expect **CLVN OK** and **Example Domain**. Green nodes indicate local readiness, not chat connectivity.

## Troubleshooting and access

Select Network → Check, then select an affected node. If stopped, choose Manage → Start. Restart interrupts active tasks on that channel. If green, check the selected chat tools and workspace first. Do not recreate tunnels after a single timeout.

Commands run with your macOS user permissions. Browser tools can access signed-in sessions. Connect only trusted chats. Existing local service storage is reused. Do not run both setup assistants at once or remove shared data during upgrades.

Independent fork. [License: MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md).

[Architecture · Архитектура](ARCHITECTURE.md) · [Support](SUPPORT.md)
