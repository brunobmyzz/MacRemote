# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

## Added

- **Choose the port for your tailnet address.** MacRemote always used port 7443, so it couldn't share on your tailnet if another app, such as T3 Code, already had it. The **Tailnet** card now has a **Port** field, and when a port is taken it offers the next free one, such as **Use Port 7444**. The port is part of the address, so apps connected at the old address need the new one. ([#30](https://github.com/viticci/MacRemote/issues/30))

## Changed

- **A new Instant Link says Public only when it works.** Cloudflare can take from a minute to more than ten to set up a new Instant Link address. MacRemote used to say **Public** right away, so apps got an "address not found" error. It now shows **Waiting for Cloudflare…** until the address exists, with a note to leave it running, because starting over gets a new address and a new wait. **Stop Sharing** is there if you don't want to wait. Your Domain isn't affected.
