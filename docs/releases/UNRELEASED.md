# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

## Changed

- **Apps can recover long command results without running the command again.** When MacRemote shortens the output and saves a file, apps that read only the structured reply now get the same download link. The reply tells them whether the size limit cut the saved output and, separately, whether the command stopped early.

- **Connected apps know that sharing is per app.** The MacRemote skill, the instructions apps read before they use your Mac, still described sharing as the same for every app. It now says you choose which apps get each tool and skill, so when an app can't find something you named, it tells you it isn't shared with that app.
