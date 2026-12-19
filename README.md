<p align="center">
  <img src="docs/images/banner.png" alt="MacRemote: let your AI apps use your Mac. Only the parts you choose." width="100%">
</p>

<p align="center">
  <a href="https://github.com/viticci/MacRemote/releases"><b>Download MacRemote 1.6.1</b></a><br>
  macOS 26 or later · Apple silicon and Intel · Free and open source (MIT)
</p>

<p align="center">
  <a href="INSTALL.md">Install</a> ·
  <a href="docs/GUIDE.md">Guide</a> ·
  <a href="docs/releases/1.6.1.md">Release Notes</a> ·
  <a href="SECURITY.md">Security</a>
</p>

---

## What Is MacRemote and Why I Made It

I use AI agents every day, on every device I own. Most of them run in isolated cloud sandboxes that have no access to my Mac's tools and local MCP servers. MacRemote is designed to close that gap in a secure, permission-based way.

A lot of the stuff I care about lives on my Mac: my reminders and notes, my files, assets for articles I'm researching, and a pile of command-line tools I've built over the years. I wanted my AI apps to use those things, from my iPhone or anywhere else, without jumping through the hoops of serving a Cloudflare Tunnel myself and dealing with a terminal.

So I made MacRemote. It's a native Mac app that shares the tools you pick with ChatGPT, Claude, Muse, Grok Bot, and other AI apps over MCP. MacRemote is based on the latest MCP spec ([2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28)) and comes with initial support for new features such as [Skills](https://modelcontextprotocol.io/extensions/skills/overview), [Tasks](https://modelcontextprotocol.io/extensions/tasks/overview), and [File Uploads](https://modelcontextprotocol.io/community/working-groups/file-uploads) over MCP. It also supports [MCP Apps](https://modelcontextprotocol.io/extensions/apps/overview) and is backwards-compatible with earlier MCP versions.

The idea is simple: your Mac, your rules. You choose every tool an app can see. You approve every new AI app that wants to connect to your Mac. Anything that can change something asks you first and shows you exactly what it's about to run.

## What It Does

- **Shares the tools you choose, with the apps you choose.** Add a
  command-line app, a single workflow from one, or a whole bundle from the
  Library. Share each tool with all your apps or only some of them, and stop
  sharing it at any time.
- **Keeps your skills in one place.** Write and edit your own skills in
  MacRemote, and share them with every app you connect, along with skills
  from your MCP servers and the ones already on your Mac. Apps without skills
  support can read them too.
- **Brings your existing MCP servers along.** MacRemote can import the MCP
  servers you've already set up for Claude Desktop, Claude Code, Codex, Cursor,
  VS Code, and others, and share them from one place. You can also add a
  server in MacRemote itself, by its command or its address on your Mac.
- **Moves files, carefully.** Built-in File Transfer tools can list, find,
  read, write, edit, receive, and download files, but only in the folders you
  allow.
- **Goes public in a few clicks.** An **Instant Link** gives you a temporary
  address with no account. **Your Domain** gives you a stable address on a
  domain you own through Cloudflare.
- **Or stays on your tailnet.** If you use Tailscale, **Share on Your
  Tailnet** gives your own devices an address that nothing outside your
  tailnet can reach.
- **Looks good in chat, if you want it to.** Apps that support MCP Apps can
  show results as cards; turn them on for all tools or only some. Every app
  also gets the result as text and structured data. When MacRemote saves
  a long result, both include a download link so the app can get the output
  without running the command again.
- **Stays up on an always-on Mac.** MacRemote can open at login, start its
  server, and bring your tailnet address or your own domain back online by
  itself after a restart.
- **Works with my apps out of the box.** If you use RemCTL, NotesCTL,
  MailCTL, PhotoCTL, MusicCTL, or Apple Frames, MacRemote finds them, keeps
  their tools current, and knows how to share them safely. All of them are
  optional.

## How It Keeps Your Mac Yours

MacRemote is not a remote shell, and that's on purpose.

- **No shell, ever.** Every tool runs as one exact program with an exact list
  of arguments. There are no pipes, wildcards, or `~` expansion, and shells
  like `bash` and `zsh` can't be added as tools.
- **You approve every app.** A new app shows a six-digit code in its sign-in
  page and in MacRemote. Approve only when they match.
- **Tools that change things ask first.** You see every argument in full,
  invisible characters included, before anything runs. You can choose
  **Always Allow** for one app and one tool when you trust it.
- **The server stays on your Mac.** MacRemote listens only on this Mac.
  Cloudflare or Tailscale carries requests to it, but MacRemote checks every
  sign-in itself.
- **Secrets stay put.** SSH keys, cloud credentials, Keychains, and other
  protected locations are never reachable through File Transfer, even if you
  allow the whole Mac.
- **You can pull the plug anytime.** Sign out one app or all of them, or stop
  the public link or tailnet sharing. Quitting MacRemote always stops both.

The full design is in [Architecture and Security](docs/ARCHITECTURE_SECURITY.md)
and the [Threat Model](docs/THREAT_MODEL.md).

## Get Started

You need macOS 26 or later, an AI app that can connect to an MCP server (like
ChatGPT or Claude), and at least one tool to share. You don't need Xcode,
Homebrew, or a Cloudflare account. MacRemote installs and verifies the one
helper it needs by itself.

1. **Download it.** Get `MacRemote-1.6.1-macos-universal2.zip` from the
   [latest release](https://github.com/viticci/MacRemote/releases) on GitHub.
2. **Install it.** Unzip it, move **MacRemote** to Applications, and open it.
   It's signed and notarized by Apple, so it opens like any other app.
3. **Pick a tool.** For your first test, select **Current Date** in the
   Welcome window. It's read-only and built into macOS.
4. **Go public.** Choose **Instant Link**, install the helper if asked, and
   choose **Start Instant Link**. Cloudflare can take from a minute to more than
   ten to set up the address; leave MacRemote running until it says **Public**,
   because starting over starts a new wait. If you want to run it at your stable
   domain name, read [Your Domain](INSTALL.md#your-domain).
5. **Connect your app.** Paste the public URL, which ends in `/mcp`, into
   ChatGPT, Claude, or another MCP app. Your browser and MacRemote both show a
   six-digit code. Approve the request in MacRemote only when they match.

That's it. Ask your AI app what day it is, and the answer comes from your Mac.

[INSTALL.md](INSTALL.md) covers the first run in detail, including how to
check that the app is the notarized one and how to set up a permanent address
with [Your Domain](INSTALL.md#your-domain).

ChatGPT users should also read
[Connect ChatGPT](docs/CHATGPT.md).

## Documentation

| Read this | For |
|---|---|
| [Install](INSTALL.md) | Your first run, step by step, and building from source |
| [Guide](docs/GUIDE.md) | Everything else: sign-in methods, Cloudflare, approvals, File Transfer, skills, permissions, and troubleshooting |
| [Connect ChatGPT](docs/CHATGPT.md) | Adding MacRemote to ChatGPT, and what has not been checked yet |
| [Federico Viticci tools](docs/FEDERICO_CLI_TOOLS.md) | What MacRemote shares from my command-line apps |
| [Release notes for 1.6.1](docs/releases/1.6.1.md) · [1.6](docs/releases/1.6.md) · [1.5](docs/releases/1.5.md) · [1.4.2](docs/releases/1.4.2.md) · [1.4.1](docs/releases/1.4.1.md) · [1.4](docs/releases/1.4.md) · [1.3.2](docs/releases/1.3.2.md) · [1.3.1](docs/releases/1.3.1.md) · [1.3](docs/releases/1.3.md) · [1.2.1](docs/releases/1.2.1.md) · [1.2](docs/releases/1.2.md) · [1.1.2](docs/releases/1.1.2.md) · [1.1.1](docs/releases/1.1.1.md) · [1.1](docs/releases/1.1.md) · [1.0](docs/releases/1.0.md) | What changed in each update, and what MacRemote 1.0 does and its known limits |
| [Security](SECURITY.md) | The rules, and how to report a problem |
| [Architecture and Security](docs/ARCHITECTURE_SECURITY.md) · [Threat Model](docs/THREAT_MODEL.md) | How it all works, and why |

## Building From Source

MacRemote is a Swift package with no Xcode project.
[Build from source](INSTALL.md#build-from-source) covers building, testing, and
packaging a release.
[CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) have the rules
for changing it.

```text
App/        SwiftUI app entry point
Models/     Domain models
Services/   Server, tunnel, sign-in, process, and tool services
Stores/     App state and persistence
Views/      SwiftUI views
Support/    Formatting and small helpers
Widget/     The page that shows formatted results in MCP apps
Resources/  Icon, bundled assets, and third-party notices
Tests/      Swift and Python tests
Tools/      Icon and banner build scripts, stress and benchmark harnesses
docs/       Guides, design, security, and release notes
script/     Build and release scripts
```

## License

MIT. Use it for anything; keep the copyright notice and the permission notice
with every copy. See [LICENSE](LICENSE); the app carries the same file in
`MacRemote.app/Contents/Resources/LICENSE`.
The third-party app icons in `Resources/ConnectedAppIcons` keep their own
terms.

---

<p align="center">
  Made by <a href="https://www.macstories.net">Federico Viticci</a>.<br>
  Copyright © 2026 Federico Viticci.
</p>
