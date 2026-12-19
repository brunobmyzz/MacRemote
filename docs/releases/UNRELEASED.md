# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

- MacRemote no longer leaves a copy of its network requests in `~/Library/Caches`. Earlier versions let macOS keep that cache, and it could hold the Cloudflare API token and the sign-in tokens of local MCP servers. MacRemote deletes the old cache the first time it starts. If you typed a Cloudflare API token into MacRemote, replace it in Cloudflare's dashboard.
- The File Transfer tools can no longer reach `~/Library/Caches`, `~/Library/Cookies`, and `~/Library/HTTPStorages`, where macOS keeps apps' network data, sign-ins included.
- MacRemote no longer follows a redirect from an MCP server to another host, and hides its own sign-in if a server repeats it in an error message.
