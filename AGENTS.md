# Agent Instructions

This repo builds a macOS app that exposes user-approved local CLI tools, and the
tools of MCP servers the owner chooses, over remote MCP. Keep the implementation
generic: RemCTL, Apple Frames, Codex, and every other command are optional
tools, not special product modes. A first-party CLI
that ships its own MCP server (RemCTL, NotesCTL, MailCTL, PhotoCTL, MusicCTL) is
bridged through the generic MCP bridge; MacRemote does not describe its tools a
second time.

## Read this before touching the UI

The UI was fully redesigned for macOS 26/27 Liquid Glass on 2026-07-01. The
design is **authoritative and documented** — do not invent UI, and do not revert
to pre-redesign patterns:

- `docs/design/DESIGN-SPEC.md` — information architecture, every page's layout,
  onboarding flow, the parity mapping (§7), and the binding decision log (§1.2,
  decisions D1–D106). When in doubt about *what* a screen does, this wins.
  Removing a feature is allowed when the decision log records it.
- `docs/design/DESIGN-GUIDELINES.md` — the living rulebook: design tokens,
  component library, the Liquid Glass usage map, and the copy glossary. When in
  doubt about *how* something should look or read, this wins.
- `docs/design/IMPLEMENTATION.md` — the as-built map: scenes, file layout,
  component locations, and the AppModel API surface the views bind to. Start here
  to navigate the code.

Every switch is `.toggleStyle(.deferredSwitch)`, never `.toggleStyle(.switch)`
(D95): a system switch changed during SwiftUI's update can freeze the app
while Screen Sharing or another accessibility client is watching (#14). A
`.formStyle(.grouped)` Form that holds toggles also needs
`.toggleStyle(.deferredFormSwitch)`, since its toggles are system switches.

If a change contradicts these docs, either follow the docs or update the docs in
the same change and say why. Silent drift from the spec is a defect.

## Toolchain (Command Line Tools, macOS 26.5 SDK)

**Always build and test with the commands below.** They pin the build to Command
Line Tools and the macOS 26.5 SDK. Full Xcode may also be installed; these
commands do not use it. Under Command Line Tools (Swift 6.4), the default macOS
27 SDK is unusable because its SwiftUI `@State` macro plugin ships only with
full Xcode, and Command Line Tools no longer include XCTest.

```bash
DEVELOPER_DIR=/Library/Developer/CommandLineTools \
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
swift build
DEVELOPER_DIR=/Library/Developer/CommandLineTools \
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
swift test
```

`script/build_and_run.sh` sets `DEVELOPER_DIR` to Command Line Tools and, when
the 26.5 SDK exists, sets `SDKROOT` to it, so it works with no environment
setup. It replaces any `SDKROOT` the caller set. `script/package_release.sh`
sets the same pin and stops if the 26.5 SDK is missing.

`Package.swift` targets `.macOS(.v26)` / tools-version 6.2 and carries
path-guarded CLT test-linking workarounds (harmless under Xcode). Tests use
**Swift Testing** (`import Testing`, `@Test`, `#expect`), not XCTest. Write zero `#available` checks and no macOS-27-SDK-only APIs
(`visibilityPriority`, `ToolbarOverflowMenu`).

`script/build_and_run.sh` (run/verify modes) `pkill`s the running app before
relaunching — which also kills any child `cloudflared` tunnel. If a live tunnel
is serving a session, prefer `--build-only`.
MacRemote's connection paths are its loopback URL on this Mac, an
app-managed Cloudflare public link, and sharing on the owner's tailnet with
Tailscale Serve (D93). Do not add another tunnel product or connection state
without an explicit design decision.

MacRemote can install its own pinned copy of Cloudflare's helper
(`CloudflaredManager`, decision D44) under
`~/Library/Application Support/MacRemote/CloudflaredHelper/`. That copy is **app
infrastructure, not a user tool**: it must never enter
`ExecutableLocator.searchDirectories`, never be offered through
`preset.cloudflared.*` or the CLI scanner, and never appear in `tools.json`.
Only `CloudflaredManager` resolves it, and only `TunnelService`/`CloudflareService`
launch it. Launch precedence is live-session pin > managed copy > external
(Homebrew/PATH) copy; MacRemote removes only its own copy and never touches one
the user installed.

While a helper runs, a second `MacRemote` process runs beside it: the tether
(`Services/HelperTether.swift`), the app's own executable started with
`--tether-helper`. It stops the helper if the app crashes or is killed. Keep
`MacRemoteMain.main()` checking for that flag before any app code, and never
pass a tether executable from tests.

Wrangler, which Your Domain can use, is also looked for where mise and nvm put
it (`ExecutableLocator.wranglerPath`, D105). Keep those folders out of
`searchDirectories`: mise's commands are all links to `mise`, and their Node
and Python would take over other tools' scripts.

The Tailscale command is app infrastructure too (`TailnetService`, D93). It is
looked for only at its fixed paths (`TailnetService.commandPaths`), never in
`ExecutableLocator.searchDirectories`, never as a tool or preset. MacRemote runs
`tailscale serve --https=<port> http://127.0.0.1:<port>` in the foreground as its
own child, with a tether and a child record (`tailnet-helper.json`). Never add
`--bg`, Funnel, `serve reset`, or a `--yes` that replaces another mount, and
keep the port one Funnel can't publish: the owner may choose it (D102,
`TailnetService.canUse`), and it never changes by itself. When testing, never run a `tailscale`
command that changes the owner's Serve configuration; the tests use a fake
`tailscale` script.

When you change the pinned helper version in `Models/CloudflaredManifest.swift`,
add the outgoing release's executable digests to
`CloudflaredManifest.earlierExecutableSHA256`. Without them, the helper already
installed on a user's Mac fails verification after the app update and the
public link stays unavailable until a manual reinstall.

## UI rules (enforced — a violation fails review)

- **Liquid Glass is falsifiable.** The only `glassEffect(` call sites live inside
  `Views/ConnectionHero.swift`. Everything else uses system button styles
  (`.glass` / `.glassProminent`), `safeAreaBar`, and standard materials. `grep -rn
  'glassEffect(' Views` must return only ConnectionHero hits. No glass on the
  content layer (lists, forms, cards), no glass-on-glass, no `.clear` glass, no
  `ultraThinMaterial` blur imitations.
- **Design tokens only.** Spacing/radii/type/color come from
  `Views/DesignSystem/Tokens.swift` (`Space`, `TypeRamp`, semantic colors). No
  `.font(.system(size:))`, no hardcoded hex in-app (brand azure appears only in
  onboarding art and the served web pages).
- **Copy follows the glossary** (GUIDELINES §4.2/§4.3). One term per concept:
  it's an **app** (not "client"), tools **ask first** (not "host-gated"), the
  **public link/URL** (not "tunnel URL" in body copy), **sign-in method** (not
  "privacy"/"access mode"). Never surface `argv`, `PKCE`, `tools/list`,
  `loopback`, or `FDA` in visible UI copy. Buttons are verb-first.
- **Truthful status only.** No fake "all green" checklists. Server/tunnel/
  readiness state must reflect the real state machines
  (`AppModel.connectionReadiness`, etc.).
- **An icon is not an identity.** `Models/ConnectedAppIdentity.swift` picks a
  picture from strings the app supplied about itself (`client_name`, redirect
  URIs) — attacker-controlled input. Matching a brand grants zero privilege and
  changes no security decision; authentication, Always Allow, token validity,
  and revocation stay keyed on the client ID and the OAuth trust ID.
  `grep -rn 'ConnectedAppIdentity' Services Stores` must stay empty. Never draw
  a verification claim ("Verified", a checkmark badge) next to a brand mark, and
  never bundle artwork without a license entry in
  `Resources/ConnectedAppIcons/MANIFEST.json`.
- **Approvals never get quieter.** Pending OAuth / tool-call approvals surface in
  the floating, non-activating Approval window plus Dock/menu-bar/notification
  escalation (never a navigation hijack, never an inline menu-bar approve, never
  an Approve in a notification, never an "approve all"). See decisions D2–D4
  and D68.

## Core rules (unchanged)

- Do not edit installed user CLIs. Fix MacRemote, docs, or presets instead.
- Do not introduce shell execution for tools. Use exact executable paths and argv
  arrays. Native built-in tools (`ToolBackend.native`) are the sole exception to
  the "exact executable path + argv" rule: they implement behavior directly in
  Swift. The `download_zip` tool shells out to `/usr/bin/tar` via an argv array
  only (still no `/bin/sh`).
- Do not hardcode user-specific absolute home paths in code or docs except in
  test fixtures that explicitly require a fake path.
- Do not make any first-party CLI required. Each appears only when its
  executable is detected.
- Preserve user-defined tool data. Avoid deleting
  `~/Library/Application Support/MacRemote/tools.json` unless the user asks to
  start fresh.
- Treat macOS privacy as per-tool metadata. Use `permissionRequirements` instead
  of CLI-specific checks where possible.

## Cross-host MCP invariants

- The current protocol is `2026-07-28`. Modern requests use stateless
  `server/discover`, `MCP-Protocol-Version`, required per-request
  `params._meta` with `protocolVersion` and `clientCapabilities`; `clientInfo`
  is optional. Modern requests also carry `Mcp-Method`, conditional `Mcp-Name`,
  and schema-driven `Mcp-Param-*` mirrors. Preserve legacy
  `initialize`/session compatibility for all three supported versions:
  `2025-11-25`, `2025-06-18`, and `2025-03-26`. Do not silently downgrade after
  a recognized modern-protocol response or error.
- Keep standard MCP and MCP Apps fields primary. ChatGPT-specific `_meta` keys
  are additive compatibility aliases; never replace the standard field with an
  OpenAI-only field.
- Result cards are the owner's choice and **off by default** (decision D77):
  Settings › General ▸ Result Cards holds one global switch plus one switch
  per tool family (`Models/ToolFamily.swift`). The server gets the choice
  through its `resultCardPreferences` provider, read on every request. A
  shared tool links the widget only when the client negotiates MCP Apps, the
  catalog allows a card (`widgetPresentation.automatic: false` suppresses it
  for intermediate lookups and diagnostics), and the owner's choice allows it.
  Linked tools use standard `_meta.ui.resourceUri` with the versioned
  `ui://macremote/output-v9.html` cache key. A tool without a curated profile
  uses the safe `semanticResult` profile; that is not the same as having no
  widget. A result without `net.viticci.macremote/ui` means the card is off: the
  widget draws nothing and reports a height of 0, because a host can keep
  linking the card from a tool list it cached earlier (D78). An unlinked tool and its results carry no UI metadata or aliases,
  while text `content` and `structuredContent` stay identical. The choice is
  presentation only: never put it in `tools.json`, a security fingerprint, a
  permission epoch, or an approval decision. Keep `ui://macremote/output-v8.html`, `ui://macremote/output-v7.html`, `ui://macremote/output-v6.html`, `ui://macremote/output-v5.html`,
  `ui://macremote/output-v4.html`, `ui://macremote/output-v3.html`,
  `ui://macremote/output-v2.html`, and `ui://macremote/output` readable for
  existing clients. The pretty UI and its clipboard action must not expose raw
  JSON, terminal commands, executable paths, local paths, credentials, hidden
  metadata, or user-only content. Use a new URI for a future breaking widget
  change.
- Preserve meaningful text `content` and `structuredContent` for Claude, generic
  MCP clients, and hosts that do not render widgets. Widget actions must re-enter
  normal authenticated `tools/call` and the existing Mac-side approval gate.
- Bridge-backed tools keep MacRemote's uniform outer result envelope, but their
  `stdout` is the assistant-visible upstream semantic payload: prefer upstream
  `structuredContent`, otherwise unwrap one assistant-visible text content
  block, otherwise use the assistant-visible content-block array. Content with
  `annotations.audience` containing `user` but not `assistant` stays out of
  unannotated `stdout`. Omit a bare JSON text fallback only when it is
  structurally equal to `structuredContent`; append every other distinct,
  annotated, or multimodal block as real outer MCP content. Preserve upstream
  `_meta` and nonstandard top-level fields under collision-safe MacRemote
  result-meta namespaces. At the transport cap, spill assistant-visible,
  user-only, and hidden metadata into separate artifacts. Keep audience hints
  on both content links and expose the hidden metadata pointer only in outer
  `_meta`; never expose user-only content or upstream `_meta` through
  assistant-visible `content`. The configured tool output limit remains a hard cap: omit excess
  preservation context atomically, return `reason:"output_limit"`, and explain
  the loss in stderr. Map upstream `isError` to a failed execution. Do not
  product-special-case payload schemas.
- Every tool carries top-level `securitySchemes` and the `_meta.securitySchemes`
  back-compat mirror. Server instructions stay concise and host-neutral in both
  modern discovery and legacy initialization.
- CORS uses exact origin reflection with `Vary: Origin`, never `*`. The trusted
  ChatGPT origins are allowed only for a canonical public request base, never to
  turn direct loopback into a browser-accessible endpoint.
- Authenticate a valid MCP path before method dispatch. Unauthenticated
  GET/DELETE receives `401` discovery; authenticated GET/DELETE receives `405`.
- **Dynamic OAuth is the product default sign-in method**
  (`ConnectorAuthMode.productDefault`, decision D42). A fresh install starts
  there regardless of the selected app, and an unreadable persisted value falls
  back there. OAuth Client Secret and Single Header live under the Advanced
  disclosure in Settings › General, which holds the one D11 picker
  (`grep -rn 'setConnectorAuthMode' Views` must return only `SettingsView.swift`).
  The app picker is **advisory** (D43): it swaps setup instructions and never
  changes the sign-in method or mints a credential. The persisted key stays
  `MacRemote.connector.accessMode`; every existing raw value keeps working.
  ChatGPT connects as a custom MCP server through MacRemote's app-managed
  Cloudflare URL with Dynamic OAuth/DCR (`docs/CHATGPT.md`). Single Header remains a generic
  interoperability option for MCP apps that can send one static
  `Authorization` header. Do not put the generated bearer value in source,
  checked-in profiles, logs, or test output.
- Do not describe MacRemote as embedding the OpenAI Apps SDK, or claim live
  ChatGPT proof, submission, publication, or publication readiness without that
  separate evidence. The implementation is hand-written Swift MCP with additive
  host compatibility.
- Do not claim complete MCP or OAuth conformance. Client Identifier Metadata
  Document (CIMD) support is not advertised and remains deferred. MacRemote
  never fetches a client document. `Services/PublishedOAuthClient.swift` lists
  the few published client IDs it accepts from a built-in copy (Claude's hosted
  apps); do not turn that list into a fetch.

## Modern protocol and MCP Apps

- `Services/MCPUpstreamProtocol.swift` owns modern request metadata, mirrored
  header construction, modern discovery validation, and the recognized
  legacy-fallback boundary shared by HTTP and stdio bridge clients.
- Local MCP discovery deduplicates only an exact canonical runtime contract:
  HTTP uses the complete URL plus credential-safe header bindings; stdio uses
  the exact command, full argv, startup timeout, and credential-safe environment
  bindings. Exact duplicates declared in several configs merge every discovery
  owner. Reconciliation removes an imported family only after every readable,
  non-manual owner disappears; an unreadable owner fails closed and preserves
  it. The MCP scanner reads the explicit config paths in `MCPConfigLocator` and
  Claude Extension `manifest.json` files, not general Codex or Claude plugin
  registries. One of those paths is MacRemote's own list of servers the owner
  added (D94, D103, `~/Library/Application Support/MacRemote/mcp-servers.json`,
  source `macremote`). Only `AddedMCPServers` writes it (owner-only, never
  through a link, never over a file it can't read); it is an ordinary owner
  for reconciliation, never `manual`. It is also the only list that can declare
  a server on another computer: such a row in another app's config is dropped
  before dedupe and before reconciliation (`LocalMCPScanner.isOwnersToUse`), so
  it can't own or keep anything. One narrow exception (D84): `FoundSkillScanner` reads skills from
  `~/.claude/skills/<name>/`, `~/.codex/skills/<name>/`,
  `~/.agents/skills/<name>/`, and the newest version of each plugin's
  `~/.claude/plugins/cache/<marketplace>/<plugin>/<version>/skills/<name>/`:
  only `SKILL.md` and the Markdown files directly in `references/`, and only for
  a skill whose folder name, frontmatter `name`, or plugin name matches a tool
  family MacRemote already has. To match by `name` it reads the first 8 KB of
  that SKILL.md with `SkillFrontmatter`; a skill that matches nothing is
  dropped, never kept or shown.
- `Services/MCPAppsMetadata.swift` owns the standard MCP Apps extension,
  tool/resource metadata, the versioned `ui://macremote/output-v9.html` URI, the
  catalog eligibility/default `semanticResult` policy, and additive legacy/OpenAI
  aliases. Do not duplicate those constants in the server, scanners, or views.

## Tool Definitions

User tools are persisted as JSON dictionaries with:

- `name`, `summary`
- `executablePath`
- `argumentPattern`
- `parameters`
- `capability`: `readOnly`, `write`, or `destructive`
- `category`
- `permissionRequirements`
- `backend`: `process` (default), `mcpHTTPBridge`, `mcpStdioBridge`, or `native`.
  Native tools are the built-in File Transfer group (`filesystem_*`); they run
  in-process (no subprocess, no `argv`), carry a placeholder `executablePath`,
  and are defined in `Services/FileTransferToolCatalog.swift`. They are never
  written to `tools.json`, are always present, and default to Not Shared (DL-2
  first-seen pattern).

Two authoring modes (UI names, per decision D7 — do not call these "Full Access"):

- **Flexible Command** — broad command delegation:
  ```text
  argumentPattern: ["{args}"]
  ```
- **Fixed Command** — narrow, schema-driven tools:
  ```text
  argumentPattern: ["--json", "search", "{query}"]
  ```

Federico Viticci's six CLIs use two surfaces. RemCTL, NotesCTL, MailCTL,
PhotoCTL, and MusicCTL ship their own MCP servers, so
`Services/FirstPartyMCPProviderCatalog.swift` declares only how to detect and
launch each server plus a short per-tool policy (category, every-call defaults,
timeout, widget profile, row actions); the scanner synthesizes one
`first_party` candidate per installed CLI, folds any Claude Code, Codex, or
Claude Desktop config row that launches the same server into it, and
`bridgeTools` applies the policy. Bridged ids are `<server>_<tool>` without a
doubled prefix, tool contracts are the CLI's own, and permissions belong to the
CLI's signed helper, so bridged tools declare none. Consecutive stdio calls
reuse one warm server process per launch contract for 60 seconds
(`MCPStdioSessionPool`); a probe, a changed executable, a failed exchange, or
app quit discards it.

An added provider follows its CLI (DESIGN-SPEC D86): the launch and activation
refresh re-imports it, one provider at a time, when its import stamp (the
provider's `policyRevision`, bumped by hand when its policy changes, plus the
executable's stat line) differs from the one saved after its last successful
import, or when its tools name a path the CLI moved from, and retries a failed
import on the next activation. That import lists tools and runs none; it never
imports a CLI the owner did not add. Every MCP import, first-party or not, takes
its turn in one queue and carries an `MCPImportIntent` (`.automatic` <
`.signIn` < `.update` < `.add`). Only `.add` shares a family the owner does not
have, and only when its server is on this Mac (D103); any other import whose
family is gone changes nothing. Every refresh of an existing family (Update,
quiet re-import, carry-over, adoption) adds new tools Not Shared, frees an existing
id only for the upstream tool that held it, an import the owner did not start
never shares a new tool, and a changed tool loses Always Allow through its
security fingerprint. Do not special-case either rule. The synthesized candidate is owned by its provider,
not its path, so a moved CLI keeps its tools; MusicCTL is detected by
`musicctl` only. Any tool a first-party server marks destructive asks on
every call. The same path carries
the tools of the retired RemCTL (9), NotesCTL (19), and MusicCTL (16) process
catalogs over to the bridged tools of the same ids, but only rows still as that
catalog installed them (`FirstPartyMCPProvider.legacyInvocationFingerprints`
and `legacyExecutableNames`); an edited row keeps its id and sharing. A bridged
tool that holds a suffixed id because a legacy row had the plain one moves to
the plain id with its own sharing and permission epoch, and an unedited legacy
row no bridged tool takes is removed only when it is Not Shared (D87). It adopts a family
imported under a plain name whose config row now folds into a provider. Only a
launch of the same server folds or is adopted: no `env`, and the serve
arguments give or take one `--client <label>` pair. The scanner applies that
rule to the config row, and the import to the family's saved launch
(`adoptableImportedMCPTools`), whose result is also the set the replace
removes. **Federico Viticci** in Tools and the Library means all
of his installed CLIs, bridged or not (`DefaultToolPresetPublisher.isFedericoTool`,
`AppModel.installedFirstPartyProviders`); the provider list is re-detected,
never computed in a view's body.

The sixth, Apple Frames, is a process catalog over the generic tool model: 5
Fixed Commands plus 1 Destructive, every-call Flexible Command: 6 tools.
`everyCall` sets the default (asking on every run) and adds a
heavier consent step; it is not a lock, so an explicit Always Allow grant from
the owner overrides it and revoking restores the asking. The complete ids,
typed inputs, exact argv recipes, and approval rules for both surfaces are in
`docs/FEDERICO_CLI_TOOLS.md`.
D88 removed the Alexandria, HabitCTL, PocketCTL, OverCTL, GoodLinksCTL, and
Iris catalogs. Their saved tools stay as ordinary process tools: each keeps
its recipe in `tools.json`, a retired widget profile decodes as
`semanticResult`, and a launch step run once (`AppModel.lostFlexibleCommandRules`)
removes any Always Allow on a Flexible Command for those CLIs, because it lost
the argument rules that limited it. Do not bring those rules back for one CLI.
Matter and Readwise are ordinary third-party discoveries. A complete first-party
provider Update from Catalog is authoritative and retires obsolete provider IDs;
do not add legacy aliases for retired ids. Update from Catalog never adds a tool,
in any scope (D91): it refreshes, adopts, and retires only. Adding missing
presets goes through the Library's Add or Install (`addUserTools`).

A complete first-party provider refresh may adopt one scanner-created process
tool only when its provenance-backed execution signature uniquely matches one
current preset and the stable semantic ID is absent. Preserve exposure, create a
new permission epoch, and clear Always Allow grants for both identities. Never
adopt hand-authored or ambiguous equivalents, and never adopt during an ordinary
Add operation.

MusicCTL owns `provider.musicctl` and category `music`.
`musicctl_new_releases` has a 3,600-second timeout. Until the carry-over
replaces it, a legacy `musicctl_run` process tool keeps the MusicCTL rules in
`FirstPartyFlexibleCommandPolicy`: it blocks onboarding, raw requests, auth
configure/setup/login/logout, config set/unset, and private-key
file/stdin/reference inputs. Keep them while such a tool can exist. RemCTL and
NotesCTL have no such rules (D61 removed NotesCTL's); a legacy `remctl_run` or
`notesctl_run` asks on every call by default; an Always Allow the owner already granted for it still applies until the carry-over replaces it.

A modern `tools/call` whose request declares the MCP Tasks extension
(`io.modelcontextprotocol/tasks`) can be answered with a task (decision D81):
at once for a tool the owner marked Long-Running or a Flexible Command call
with `run_in_background: true`, otherwise after 20 seconds of running. Every
other call, and every legacy session, runs synchronously inside its request.
Tasks live in memory in `Services/ToolCallTasks.swift`, belong to the app that
made them, and run the same `executeToolCall` path (validation, approval,
limiter). Do not add a durable task store, a Task chip, filters, or per-server
task settings: D66 removed those, and D81 keeps them out. The Long-Running
choice is presentation of delivery only: never put it in `tools.json`, a
security fingerprint, a permission epoch, or an approval decision.

A bridged server's questions (MCP elicitation, decision D82) reach the app
that made the call only through `MCPElicitationAnswering`, which the call's
`ToolCallHandoff` implements and `LocalMCPServer` installs as
`MCPElicitationRelay.current`; bridge clients call `MCPElicitationRelay.ask`.
Do not add a second path. A question is never an approval and never appears in
the Approval window: a tool that asks first is approved on the Mac before it
runs. Ask only the calling app, only in a mode declared by the request that
receives the question (a retry brings its own), never a legacy session; put
the server's name in front of the message and change nothing else; keep the
caps (16 questions at once, 32 KiB each, and 8 rounds a call, counted only in
`MCPElicitationRelay.ask` so every way of asking shares them). `requestState`
stays an unguessable handle that works once, for five minutes, bound to the client ID,
tool name, and arguments; refuse anything else with `-32602`, including a
`requestState` that is not a string, before anything runs. Upstream, declare
elicitation only in the calling app's modes, relay only `elicitation/create`,
and answer every other server request `-32601`. Follow an upstream task inside
the running call, send it `tasks/cancel` when the call ends first, and never
hand an upstream task id to an app.

Upload File (`filesystem_upload_file`, decision D83) is the one way an app
sends MacRemote a file out of band (MCP files extension,
`io.modelcontextprotocol/files`, a draft). Keep it to one tool, one route
(`PUT <MCP path>/uploads/<token>`), and one record type (`FileUploadStore`,
where every state change lives). Ask for a file only with the
draft's current shape: `input_required`, the target under the extension's key
in `_meta`, and no `inputRequests`. Never ask a request
that did not declare `upload`, and never let the first call become a task.
Validate everything that does not need the bytes, staging room included,
before approval; the transfer route authenticates like the MCP path and
matches the token to a waiting upload of the same app before it stores a
byte, and never stores more than the approved size. It is the only route that
reads a body past 128 KiB, and it reads `Content-Length` with
`HTTPRequestFraming`, as every route does. When an upload ends (used, expired,
or the server stopped), `FileUploadStore` deletes what its transfer wrote and
cuts that transfer off. Bind the destination as the first call resolved it,
and save only there. `requestState` stays an unguessable handle bound to
the client ID, tool name, arguments (compared as JSON), and approved tool
definition; refuse anything else with `-32602`. Hash the bytes yourself,
consume the record in one step before saving, and save only through
`NativeToolExecutor.save`, the held-folder save the edit tools use. Keep
targets, transfer tokens, and `requestState` out of logs and results.

Remote clients do not get shell expansion. Tell clients to pass exact argv items
and absolute paths. Edit tools through `AppModel.updateUserTool(id:draft:)`, which
preserves the tool ID and permission epoch transactionally. An unchanged security
fingerprint remains allowed; a changed contract asks again. Never delete and
re-add: recreation gets a new permission epoch and cannot inherit old allowances.

## Security invariants

- Decide approval and "Asks First" with `ToolDefinition.asksBeforeRunning`,
  never `capability != .readOnly`. A tool that `refusesAlwaysAllow` (the
  Skills tools that change My Skills, D90) asks on every call with no
  exception: the grant store keeps no grant for it and no surface offers one.
- File Transfer path decisions belong to `FileTransferPathPolicy` and compare
  file identity, not spelling; directory walks, searches, and archives must
  skip protected locations (`isProtected(path:)`, `isProtectedEntry`,
  `containsProtectedFolder`). The owner may allow any folder, up to the whole
  Mac (`reachesWholeMac`); the protected locations are then the only limit, so
  never shorten that list, and never add a second way to widen reach.
- Anything Spotlight or another index returns is checked against the policy
  path by path before it is shown (`FileNameSearch.spotlight`).
- An approval shows every argument in full (`ApprovalArgumentList`); never
  shorten, summarize, or re-parse what the owner approves. Names and values
  are drawn through `displayName` / `displayValue`, which write out hidden
  and blank characters, and the list says when it holds more than is in view.
  The sign-in card names a host only for a web address
  (`redirectDestination`).
- No surface may approve without showing the arguments or the sign-in code
  (`ApprovalRequest.verificationCode`): no Approve in notifications, no
  "approve all".
- Validate a call (`ToolExecuting.validate`) before requesting approval.
- A tool that runs without asking may only be pointed at files inside the
  allowed folders, and never at a folder that holds a protected location
  (`requireReachablePaths`). Bridged tools are checked too: their server, not
  the owner, picked the read-only label. The one exception is a tool whose
  server is on another computer (`mcpBridgeRemoteHost`), which can't read this
  Mac's files. A jq tool that runs without asking
  refuses module loading (`requireNoJQModuleLoading`), and a process tool
  refuses a URL or a path behind a protocol name (`PathError.urlOrProtocol`):
  ffprobe, tesseract, and pdftotext open those where a file is expected
  (an ffmpeg program also refuses a bare protocol name,
  `requireNoMediaProtocols`).
  Every tool process
  and every stdio MCP server starts in an empty, read-only folder
  (`ProcessRunner.emptyWorkingDirectory`). Do not give either the app's own
  working directory: it is `/`, where a relative path names any file.
- Send every network request through `PrivateNetworkSession.shared`, never
  `URLSession.shared`, which writes sign-in headers to a cache file on disk.
  The one exception is `CloudflaredDownloader`, which has its own session
  without a cache, because that download moves between a fixed list of hosts.
- Serialize JSON with `JSONSerialization.checkedData`; `data(withJSONObject:)`
  raises an uncatchable exception on non-finite numbers.
- Parse JSON from a server, an app, or a tool with
  `JSONSerialization.checkedObject`, which limits nesting before it parses,
  never `jsonObject(with:)`.
- Read pipes and files with calls that return errors (`read(2)`/`poll(2)`,
  `FileHandle.read(upToCount:)`), never `availableData` or
  `readData(ofLength:)`; set `F_SETNOSIGPIPE` on pipes the app writes to.
- No runtime path derived from `#filePath` in a release build.
- Text a client supplies about itself (name, redirect) is untrusted: sanitize it
  (`sanitizeClientName`, `parseRedirectURIs`) and never let it change a security
  decision.
- Sharing is fail-closed: a tool the app did not save itself starts Not Shared
  (`knownToolFingerprintsKey`).
- Unauthenticated endpoints must check their caps before storing anything
  (`requirePendingCapacityLocked`, `PublicRequestRateLimiter`). Per-caller
  limits key on `LocalMCPServer.publicCaller`, and every way an OAuth client
  record is made goes through `requireRoomForClientLocked`.

## MCP servers on other computers (D103)

- `LocalMCPScanner.isLoopbackMCPURL` is the one test for "on this Mac", and
  `ToolDefinition.mcpBridgeRemoteHost` the one host to name. Never take the host
  from what a server says about itself, and never say that a remote tool acts on
  this Mac, above all in an approval.
- An address off this Mac must be HTTPS, and so must every sign-in endpoint its
  server names, none of them on this Mac, and none on another computer of the
  owner's own network or tailnet (only the server's own host may be there)
  (`MCPUpstreamOAuthClient.requireTrustworthy`,
  `LocalMCPScanner.isPrivateNetworkURL`).
- The owner's own app signs in only at the token endpoint origin of its first
  sign-in (`MCPUpstreamOAuthOwnClient.signInService`), and is revoked only
  there; saving Sign-In Options clears it. MacRemote's own sign-in never sends
  a code to a port where an upstream sign-in is waiting
  (`MCPUpstreamOAuthRedirectListener.isWaiting`).
- Keys, own apps, and tokens live only in the Keychain, bound to the server's
  address: `MCPServerAccessStore` (`MacRemote.upstream-mcp-access`) and
  `MCPUpstreamOAuthStore` (`MacRemote.upstream-mcp-oauth`). `mcp-servers.json`,
  `tools.json`, and fingerprints hold a header's name and the kind of its
  source, never a value. Only MacRemote's own list may name the header for a
  saved key (`apiKeyHeader`). Never show a saved secret, put one in a log or an
  error, or send one to a connected app.
- Read every reply through `MCPHTTPResponseBody.data`, which hides a repeated
  credential, caps the size, and stops at the answer.
- Every tool of a remote server starts Not Shared, on Add too. A quiet check
  adds and updates tools and never removes one; only the owner's Refresh
  (`.update`) removes. Never ask a server whose sign-in is lost: some list fewer
  tools without one. Never import part of a tool list
  (`MCPUpstreamToolCollector`).
- Quiet checks (`queueRemoteToolChecks`) run only for imported servers, at most
  once an hour, and only at launch, on activation, when the server's page opens,
  and after an app's `tools/list`, whose reply never waits for one. Don't add a
  timer for them.
- Renew a sign-in only through `MCPUpstreamOAuthStore.refreshOnce`: services
  replace the refresh token each time, so two renewals at once end the sign-in.
  Name the sign-in to renew or forget: the stored one may be newer than the one
  a server refused. Never renew what can't be saved (a locked Keychain), never
  report a sign-in the Keychain won't open as missing, and let a quit wait for
  a renewal in progress.
  `MCPSignInRefresher` never opens a browser and does nothing while Keep
  Sign-Ins Fresh is off. Forget a sign-in only when the server refused it, never
  because it was unreachable.
- Sign Out and Remove Server… delete the secrets on this Mac first and ask the
  service to revoke them after, so both work offline.

## Skills over MCP (D84)

- Serve skills to modern requests only. Legacy sessions get no capability and
  `-32601` for `skills/*`. Never require the client to declare the extension.
- Sharing is fail-closed: only MacRemote's own `macremote` skill is shared by
  default (`SkillSharingPreferences`). Never share a bridged or found skill for
  the owner. The sharing key (`Skill.id`) names the source and where the skill
  sits in it (a server's SKILL.md URI, a folder's real path), never the name
  alone.
- Check a skill once, where it enters (`Skill`, `MCPUpstreamSkillCollector`,
  `FoundSkillScanner`): digests against the upstream listing, Claude's size
  limits, UTF-8 text. The server only reads `ServedSkillCatalog`, whose digests
  cover the exact bytes it returns.
- Read every SKILL.md header with `SkillFrontmatter`, which reads a documented
  YAML subset exactly and refuses the rest with a reason. Never guess at a
  header. A bridged file's header must equal its listing field by field.
- Read upstream skills only on a connection MacRemote already opened to import,
  check, or refresh a server. Never launch a stdio server for skills, and never
  fetch upstream when a remote app lists skills. Skills are optional: their
  read has its own short deadline after the tools. A slow or failed read never
  fails the tools and keeps the skills saved earlier.
- Look for found skills on this Mac only at launch and when the owner scans,
  never for an app's request. My Skills (D90) is read at launch, when its
  folder changes, and after a write to it. Like every scanner, run nothing and open no
  connection; never follow a link out of a resolved skill folder, and skip
  protected locations.
- The bridged and found notes and the name-clash rename must stay
  deterministic: the same inputs give the same bytes, so the digest is stable.
- A note names only the tools `tools/list` serves (the shared ones), so the
  registry is rebuilt whenever sharing changes. A skill whose family has no
  shared tool stays listed but is left out of what apps get, with a reason.
  A Markdown file in `references/` that can't be read refuses the skill; a
  skill is never served without one of its files.
- The Skills page shows what the served catalog does (`AppModel.skillState`,
  `skillPreview`), never the Share switch alone: a shared skill apps don't get
  must not look shared.

## My Skills (D90)

- The owner's one chosen folder is the only place MacRemote writes skills.
  Read it with `FoundSkillScanner.readSkillFolder`, the found-skill rules, and
  never require a tool-family match. Refuse a protected location as the
  folder.
- Every write (the Skills page, the editor, the Skills tools) goes through
  `MySkillsFolder`, which saves with `NativeToolExecutor.rewriteTextFile` /
  `createTextFile` under a path policy that reaches only the folder. Never
  write a skill file another way, never follow a link, and never write to a
  skill whose folder is not directly inside My Skills.
- Sharing defaults: created on the Skills page starts Shared; anything else
  that appears (pre-existing, another app, `skills_create`) starts Not Shared.
  A rename MacRemote makes carries the choice; any read of a folder that
  exists, at launch too, forgets the choice of a skill it doesn't find (but
  keeps the choice behind a link there that leads nowhere), and
  choosing another folder (by real path) forgets them all. Keep these rules in
  `AppModel+MySkills.swift`.
- Never act through a link: a linked skill folder is read (and watched where
  it leads) but never renamed, edited, or trashed.
- The Skills tools' read half answers only from the served catalog, with the
  same words for a skill that is not shared as for one that does not exist.
  Before approval, a write call checks a skill's existence or contents only
  when apps already get it (`validateSkillsCall`); otherwise after approval.
  The write tools ask on every call and never take Always Allow; there is no
  delete tool. A write lands through `SkillToolContext.didChange` before the
  tool answers. Nothing is read through a link before approval either
  (`planEdit`).
- The File Transfer write tools refuse a skill's SKILL.md and anything in
  its `references` (`NativeToolExecutor.isSkillFile`): an Always Allow on
  Write File must not change what every connected app reads as instructions.
  Other files in a skill's folder are ordinary files, and the read tools
  follow the File Transfer folders, so Not Shared does not hide a skill's
  file from them.
- The editor never writes over a change it has not seen: a save passes the
  text it opened, and a different or removed file on disk becomes a
  conflict. Every read of My Skills syncs every open editor. Header edits go
  through `SkillFrontmatter.setting`, never by rewriting the block, and any
  value MacRemote writes into a header (a new skill's name too) goes through
  it, so YAML never reads it as something else.
- `Resources/Skills/macremote/SKILL.md` describes what is true on `main`. Change
  it with the behavior it describes.

## MCP Description Expectations

The server exposes tool metadata aligned with the `2026-07-28` schema while
preserving the three 2025 legacy shapes:

- `name`: stable programmatic id.
- `title`: human-readable display name.
- `description`: concise behavior, argument, permission, and approval guidance.
  A bridged tool gets its server's whole description, up to 8,192 characters,
  unless the owner rewrote the summary. The saved summary stays the first 600.
- `inputSchema`: JSON Schema object for accepted arguments.
- `outputSchema`: JSON Schema object for structured results.
- `annotations`: `readOnlyHint`, `destructiveHint`, `idempotentHint`,
  `openWorldHint`, and `title`.
- `securitySchemes`: OAuth at the top level plus an identical `_meta` mirror for
  compatibility.

Modern `server/discover` returns `supportedVersions`, capabilities, concise
cross-tool `instructions`, `resultType:"complete"`, cache metadata, and
`io.modelcontextprotocol/serverInfo` under `_meta`. Legacy `initialize` returns
the negotiated 2025 `protocolVersion`, capabilities, top-level `serverInfo`, and
the same concise instructions without modern completion/cache fields. Every
shared tool whose result card is on (D77) uses standard `_meta.ui.resourceUri`
when Apps is negotiated; legacy MCP and OpenAI aliases may mirror the same URI
but never replace it.

For broad CLI adapters, descriptions must explicitly say there is no shell and
that `args` is an argv array.

Tool results carry a machine-readable `reason` code
(`ok|nonzero_exit|timeout|output_limit|killed|invalid_argument|not_approved|unavailable|internal_error`)
in `structuredContent` and `outputSchema`. Tool argument/execution failures
return a `CallToolResult` with `isError:true` + `reason`, not a JSON-RPC error.
JSON-RPC errors remain reserved for malformed envelope (`-32700`), unknown tool
or missing name (`-32602`), unknown request method (`-32601`), and internal
failure (`-32603`). Modern request validation additionally uses `-32020` for
header/body mismatch, `-32021` for a missing negotiated capability, and
`-32022` for an unsupported current protocol version, with appropriate non-2xx
HTTP status. Legacy compatibility retains its 2025 response shapes.
Notifications are acknowledged with HTTP 202. Tool executions are additionally
bounded by a global concurrency limiter
(`Services/ToolExecutionLimiter.swift`, acquired after the approval gate) that
sheds excess load with `reason:"unavailable"` — do not remove or bypass it.

Catalog policy (CLI-DISCOVERY-SPEC §6.4): the scanner's Ring-1 table (§4.3) is
catalog policy too — **no preset may wrap credential/secret managers, shells,
privilege tools, or package managers.** The scanner and the catalog share one
denylist source of truth (`Services/CLIRecommendationBlocklist.swift`); a new
preset whose executable matches `neverSuggestNames`/`neverSuggestPrefixes`
fails review.

Server info carries SEP-973 `icons` + `websiteUrl`: top-level in legacy
`initialize`, and under `io.modelcontextprotocol/serverInfo` in modern result
`_meta`. The server also serves `/`, `/favicon.ico`, `/favicon.png`,
`/macremote-icon.png`, `/macremote-icon-128.png`, and
`/macremote-icon-256.png`. See
`docs/design/IMPLEMENTATION.md` §"Connector icon" before touching any of that —
the icon that Claude.ai actually renders depends on the connector domain's
favicon, not on `serverInfo.icons`.

## Release packaging

`script/package_release.sh` is the release entry point. Its default strict mode
requires a clean checkout, Developer ID Application signing, a notary profile,
a universal arm64+x86_64 app, notarization, stapling, and Gatekeeper verification.
Do not claim a notarized or public release until that path succeeds.

Releases are notarized. The notary profile is named `MacRemote` and lives in
the login Keychain of the Mac that packages the release:

```bash
MACREMOTE_CODESIGN_IDENTITY='Developer ID Application: Federico Viticci (4W35M4UN6R)' \
MACREMOTE_NOTARY_PROFILE='MacRemote' script/package_release.sh
```

It produces `MacRemote-<version>-macos-universal2.zip` plus `.sha256` and
`.release-info.txt` sidecars. The ZIP unpacks to `MacRemote.app`. Those three
files are the assets of a GitHub release at
https://github.com/viticci/MacRemote/releases, with
`docs/releases/<version>.md` as the release text; INSTALL.md tells people to
download the ZIP from there. Each release's build number must be higher than
the last one people installed.

Write each paragraph and list item in `docs/releases/<version>.md` on one
line. A GitHub release body keeps every line break, so hard-wrapped notes show
as a narrow column.

## Docs describe the latest release

README.md, docs/GUIDE.md, and INSTALL.md's "Install the app" part describe the
latest release, the build people can download. A change that is
not released yet goes only in `docs/releases/UNRELEASED.md`. When a release
ships, fold those notes into the user docs, move them to
`docs/releases/<version>.md`, and empty `UNRELEASED.md`.
`script/package_release.sh` stops if README.md or INSTALL.md doesn't name the
version being packaged. Design, security, and contributor docs describe the
source on `main`.

`script/package_release.sh --local-signing --allow-dirty` exists only for local
packaging validation. Artifacts whose names contain `local` or `local-dirty`
must never be shipped, uploaded, or described as releases. Use
`script/verify_release.sh` to inspect an existing package, and do not treat its
non-distribution mode as Gatekeeper/notarization proof.

## Verification

For any non-trivial change:

```bash
DEVELOPER_DIR=/Library/Developer/CommandLineTools \
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
swift build
DEVELOPER_DIR=/Library/Developer/CommandLineTools \
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
swift test
python3 -m unittest discover -s Tests/Python -p 'test_*.py'
script/build_and_run.sh --verify
```

The local MCP stress harness reproduces concurrency, large-output, hang,
bad-argument, legacy protocol, modern protocol, MCP Tasks, elicitation, and
file upload scenarios against a real `LocalMCPServer` on loopback, without a public link. It is gated by
`MR_STRESS_HARNESS=1` so a normal `swift test` skips it. See
`Tools/stress/README.md`:

```bash
MR_STRESS_HARNESS=1 MR_STRESS_TOKEN=<hex> \
DEVELOPER_DIR=/Library/Developer/CommandLineTools \
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk \
swift test --filter stressHarnessServer
# then, against the endpoint file it writes:
python3 Tools/stress/run_category.py \
  <concurrency|largeoutput|hang|badargs|protocol|modern|tasks|elicitation|files>
# driver-only tests; no live server required:
python3 -m unittest discover -s Tests/Python -p 'test_stress_*.py'
```

After UI changes, also re-check the falsifiable rules:

```bash
grep -rn 'glassEffect(' Views        # only ConnectionHero.swift
grep -rn '#available' Views Stores App   # ~none
```
