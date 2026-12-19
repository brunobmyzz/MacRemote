# Unreleased Changes

Changes on `main` that are not in a released build yet. When a release ships,
these notes move to `docs/releases/<version>.md` and the user docs are updated
to match. See "Docs describe the latest release" in AGENTS.md.

- **Upload File follows the current draft of MCP file uploads.** The draft changed on December 14, 2026 in a way that breaks older versions: the server now asks for a file with an `input_required` result instead of `upload_required`, and says where to send it in the result's `_meta`. An app that reads only the older draft can't use Upload File until it is updated. Nothing is saved when that happens, and Write File still works.
