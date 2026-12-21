# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

- **Use MCP servers on the internet through your Mac.** **Add MCP Server…** in Tools now takes an `https://` address, such as Notion's or GitHub's MCP server. You set it up once on your Mac, and the apps you connect to MacRemote can use it while your Mac is awake and MacRemote is open. Sign in with your browser, an API key, or an app you registered with the service. All of its tools start Not Shared, so you choose which apps get them.
- **Your keys and sign-ins stay on your Mac.** MacRemote keeps them in your Keychain and sends them only to the service they belong to, never to your connected apps. What a tool is asked and what it answers do go through both the service and the app you use. An app you registered yourself signs in only at the service it first signed in at: if the server later names another, MacRemote sends it nothing and asks you to save the app again in Sign-In Options….
- **Sign-ins stay fresh.** MacRemote renews your MCP servers' sign-ins in the background before they expire, with no browser. Some services still ask you to sign in again after a fixed time. Turn off **Keep Sign-Ins Fresh** in Settings › General to renew a sign-in only when MacRemote next contacts its server.
- **Tool lists stay current.** While you use MacRemote, it asks each server on the internet for new and changed tools, at most once an hour. New ones start Not Shared, and only **Refresh** on the server's page removes the ones it dropped. Refresh now always asks the server again, on your Mac too.
- **See remote and local servers apart.** When you use both, the Tools page groups MCP servers under **Remote** and **On This Mac**. Click a group to see only its tools, or its arrow to fold it.
- **Your Domain finds Wrangler installed with mise or nvm.** You no longer need to move Wrangler or paste an API token.
- **Longer jobs finish in RemCTL, NotesCTL, MailCTL, and PhotoCTL.** MacRemote gave up after 60 seconds on calls these tools allow more time for, such as completing many reminders, transcribing audio, or exporting photos from iCloud. If you chose Always Allow for a tool whose limit changed (all of RemCTL's and MailCTL's changes, some of NotesCTL's, and PhotoCTL's export and run), it asks once more after the update.
- MacRemote reads tool lists that come in several pages, no longer times out on servers that keep the connection open after they answer, and gives your apps each tool's full description instead of its first 600 characters.
- Before you go back to 1.6.1, remove any MCP server that uses an API key. Version 1.6.1 can't read its tools, so it won't let you add, edit, or remove any tool.
