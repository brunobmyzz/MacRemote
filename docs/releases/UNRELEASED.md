# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

- **Use MCP servers on the internet through your Mac.** **Add MCP Server…** in Tools now takes an `https://` address, such as Notion's or GitHub's MCP server. You set it up once on your Mac, and the apps you connect to MacRemote can use it while your Mac is awake and MacRemote is open. Sign in with your browser, an API key, or an app you registered with the service. All of its tools start Not Shared, so you choose which apps get them.
- **Your keys and sign-ins stay on your Mac.** MacRemote keeps them in your Keychain and sends them only to the service they belong to, never to your connected apps. What a tool is asked and what it answers do go through both the service and the app you use.
- **Sign-ins stay fresh.** MacRemote renews your MCP servers' sign-ins in the background before they expire, with no browser. Some services still ask you to sign in again after a fixed time. Turn off **Keep Sign-Ins Fresh** in Settings › General to renew a sign-in only when MacRemote next contacts its server.
- **Tool lists stay current.** While you use MacRemote, it asks each server on the internet for new and changed tools, at most once an hour. New ones start Not Shared, and only **Refresh** on the server's page removes the ones it dropped. Refresh now always asks the server again, on your Mac too.
- MacRemote reads tool lists that come in several pages, no longer times out on servers that keep the connection open after they answer, and gives your apps each tool's full description instead of its first 600 characters.
- MacRemote no longer leaves a copy of its network requests in `~/Library/Caches`. Earlier versions let macOS keep that cache, and it could hold the Cloudflare API token and the sign-in tokens of local MCP servers. MacRemote deletes the old cache the first time it starts. If you typed a Cloudflare API token into MacRemote, replace it in Cloudflare's dashboard.
- The File Transfer tools can no longer reach `~/Library/Caches`, `~/Library/Cookies`, and `~/Library/HTTPStorages`, where macOS keeps apps' network data, sign-ins included.
- MacRemote no longer follows a redirect from an MCP server to another host, and hides its own sign-in if a server repeats it in an error message.
- Deeply nested JSON can no longer make MacRemote quit. In earlier versions, anyone who knew your public link could do that with one small request.
- Before you go back to 1.6, remove any MCP server that uses an API key. Version 1.6 can't read its tools, so it won't let you add, edit, or remove any tool.
