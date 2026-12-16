# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

## Changed

- **A new Instant Link says Public only when it works.** Cloudflare can take from a minute to more than ten to set up a new Instant Link address. MacRemote used to say **Public** right away, so apps got an "address not found" error. It now shows **Waiting for Cloudflare…** until the address exists, with a note to leave it running, because starting over gets a new address and a new wait. **Stop Sharing** is there if you don't want to wait. Your Domain isn't affected.
