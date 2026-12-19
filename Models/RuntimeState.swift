import Foundation

enum ServerStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(URL)
    case failed(String)

    var title: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .running: "Running"
        case .failed: "Failed"
        }
    }

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }
}

enum TunnelStatus: Equatable, Sendable {
    case stopped
    case starting
    /// Connected to Cloudflare, but the Instant Link's new address doesn't
    /// exist yet (SPEC D101). It can last several minutes.
    case waitingForAddress
    case reconnecting(attempt: Int)
    case unavailable
    case ready
    case running(URL)
    case failed(String)

    var title: String {
        switch self {
        case .stopped: "Stopped"
        case .starting, .waitingForAddress: "Starting"
        case .reconnecting: "Reconnecting"
        case .unavailable: "Unavailable"
        case .ready: "Ready"
        case .running: "Running"
        case .failed: "Failed"
        }
    }

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }

    /// On the way up: not public yet, and starting again would be wrong.
    var isRecovering: Bool {
        switch self {
        case .starting, .waitingForAddress, .reconnecting: true
        default: false
        }
    }
}

/// Sharing on the owner's tailnet with Tailscale Serve (SPEC D93). The
/// switch is the owner's; this is what is true now.
enum TailnetStatus: Equatable, Sendable {
    /// The switch is off.
    case off
    /// The switch is on and the local server is not running.
    case waitingForServer
    case starting
    /// Serve showed the mount; the value is the address apps use.
    case running(URL)
    /// The address stopped working and is starting again.
    case reconnecting(attempt: Int)
    /// The last start check failed; it runs again about every 30 seconds.
    case unavailable(TailnetProblem)

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }
}

/// Why sharing on the tailnet can't run (SPEC D93). Each case is one
/// sentence and one fix on the Tailnet card.
enum TailnetProblem: Error, Equatable, Sendable {
    case notInstalled
    case notConnected
    case noHTTPSCertificate
    /// Something on this Mac already uses the chosen port. MacRemote never
    /// replaces it. Carries the next port nothing uses, when there is one.
    case portInUse(UInt16, nextFree: UInt16?)
    /// Funnel is on for the chosen port, which would make the address public.
    case funnelOn(UInt16)
    /// Tailscale's answer was not in a shape MacRemote knows.
    case unreadableAnswer
    /// Serve is not turned on for the tailnet. Carries the link Tailscale
    /// printed, when it printed one.
    case serveNotEnabled(URL?)
    /// The serve process never showed its mount. Carries Tailscale's last
    /// line, when it printed one.
    case didNotStart(detail: String?)

    var message: String {
        switch self {
        case .notInstalled:
            "Tailscale isn't installed on this Mac."
        case .notConnected:
            "Tailscale isn't connected. Open Tailscale and sign in."
        case .noHTTPSCertificate:
            "Your tailnet doesn't have HTTPS certificates. Turn on MagicDNS and HTTPS Certificates on the DNS page of the Tailscale admin console."
        case .portInUse(let port, _):
            "Port \(port) is already in use on this Mac, so MacRemote left it alone."
        case .funnelOn(let port):
            "Funnel is on for port \(port), which would make the address public, so MacRemote didn't start."
        case .unreadableAnswer:
            "MacRemote couldn't read Tailscale's answer, so it didn't start."
        case .serveNotEnabled:
            "Tailscale Serve isn't turned on for your tailnet. Turn it on in the Tailscale admin console."
        case .didNotStart:
            "Tailscale didn't confirm the tailnet address."
        }
    }
}

enum CloudflareCustomDomainFailure: Equatable, Sendable {
    case loadingDomains(message: String, technicalDetail: String? = nil)
    case preparingLocalServer(String)
    case deploying(stage: CloudflareDeployStage, message: String, technicalDetail: String? = nil)

    var message: String {
        switch self {
        case .loadingDomains(let message, _), .preparingLocalServer(let message), .deploying(_, let message, _):
            message
        }
    }

    var technicalDetail: String? {
        switch self {
        case .loadingDomains(_, let detail), .deploying(_, _, let detail):
            detail
        case .preparingLocalServer:
            nil
        }
    }

    var deployStage: CloudflareDeployStage? {
        guard case .deploying(let stage, _, _) = self else { return nil }
        return stage
    }
}

enum CloudflareCustomDomainState: Equatable, Sendable {
    case idle
    case loadingDomains
    case ready
    case preparingLocalServer
    case deploying(CloudflareDeployStage)
    case deployed(String)
    case failed(CloudflareCustomDomainFailure)

    var title: String {
        switch self {
        case .idle: "Not Loaded"
        case .loadingDomains: "Loading Domains"
        case .ready: "Ready"
        case .preparingLocalServer: "Starting Local Server"
        case .deploying: "Deploying"
        case .deployed: "Deployed"
        case .failed: "Failed"
        }
    }

    var detail: String {
        switch self {
        case .idle:
            return "Paste an API token, then load your Cloudflare domains. Wrangler can also load domains when it is signed in."
        case .loadingDomains:
            return "Loading your Cloudflare domains."
        case .ready:
            return "Choose a domain and subdomain, then deploy."
        case .preparingLocalServer:
            return "Starting the local server before deploying."
        case .deploying(let stage):
            return stage.detail
        case .deployed(let hostname):
            return hostname
        case .failed(let failure):
            return failure.message
        }
    }

    var isWorking: Bool {
        switch self {
        case .loadingDomains, .preparingLocalServer, .deploying: true
        default: false
        }
    }

    var domainLoadFailureMessage: String? {
        guard case .failed(.loadingDomains(let message, _)) = self else { return nil }
        return message
    }

    var domainLoadFailureTechnicalDetail: String? {
        guard case .failed(.loadingDomains(_, let detail)) = self else { return nil }
        return detail
    }

    var deployFailure: (stage: CloudflareDeployStage, message: String)? {
        guard case .failed(.deploying(let stage, let message, _)) = self else { return nil }
        return (stage, message)
    }

    var activeDeployStage: CloudflareDeployStage? {
        if case .deploying(let stage) = self { return stage }
        return deployFailure?.stage
    }
}

struct ApprovalRequest: Identifiable, Hashable, Sendable {
    enum State: String, Sendable {
        case pending
        case approved
        case denied
        case expired
    }

    let id: UUID
    let clientID: String
    let clientTrustID: String
    let clientName: String
    let redirectURI: String
    let issuer: String
    let resource: String
    let requestedScopes: [String]
    let createdAt: Date
    var state: State

    var stateTitle: String {
        switch state {
        case .pending: "Pending"
        case .approved: "Approved"
        case .denied: "Denied"
        case .expired: "Expired"
        }
    }

    /// A short code shown both on the sign-in page of whoever started this
    /// request and on the Mac. Anyone who knows the public address can start a
    /// request and give it any name, so the name proves nothing; the owner
    /// approves only when the code on their own sign-in page matches.
    var verificationCode: String {
        Self.verificationCode(for: id)
    }

    static func verificationCode(for id: UUID) -> String {
        // The first four bytes of a random UUID are random.
        let bytes = id.uuid
        let value = (UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)) % 1_000_000
        return String(format: "%03d %03d", value / 1000, value % 1000)
    }

    /// Where the app's sign-in is sent after approval: the host for a web
    /// address, or the scheme for an app's own link type. Only a web address
    /// has a host that means anything: `anyapp://claude.ai/…` goes to
    /// whatever app owns `anyapp:`, whatever it puts where a host goes. A
    /// host with letters outside ASCII is shown encoded (`xn--…`), so a
    /// look-alike letter cannot pass for the real name.
    var redirectDestination: String {
        guard let components = URLComponents(string: redirectURI),
              let scheme = components.scheme?.lowercased() else { return redirectURI }
        if scheme == "https" || scheme == "http", let host = components.encodedHost, !host.isEmpty {
            return host
        }
        return scheme + ":"
    }
}

struct AuthenticatedClientContext: Equatable, Sendable {
    let clientID: String
    let clientTrustID: String
    let clientName: String
    let issuer: String
    let resource: String
    let scopes: [String]
    let accessTokenExpiresAt: Date
}

/// How a connected app proves it is itself at the token endpoint. Mirrors
/// `OAuthCoordinator.ClientAuthenticationMethod` so the UI stops guessing the
/// answer from a trust-ID prefix.
enum ConnectedAppAuthMethod: String, Hashable, Sendable {
    /// Public client — self-registered through Dynamic Client Registration.
    case none
    case clientSecret
    case clientSecretBasic
    case clientSecretPost

    var isConfidential: Bool { self != .none }
}

/// What the app's sign-in is actually doing right now. Three states, because a
/// freshly approved app that has not exchanged its code yet is neither signed
/// in nor expired — showing it as "expired" was a lie.
enum ConnectedAppSessionState: String, Hashable, Sendable {
    /// At least one live access or refresh token.
    case active
    /// Approved, code still valid, no tokens exchanged yet.
    case awaitingSignIn
    /// Approved once; every token has lapsed.
    case expired

    /// Listing order: what works, then what is mid-flight, then what lapsed.
    var sortRank: Int {
        switch self {
        case .active: 0
        case .awaitingSignIn: 1
        case .expired: 2
        }
    }
}

struct ConnectedClient: Identifiable, Hashable, Sendable {
    let id: String
    let trustID: String
    /// The name the app sent. It picks the app's icon and stays in Details.
    let name: String
    /// What MacRemote calls the app (SPEC D96): the owner's nickname, or the
    /// sent name, numbered when several connected apps sent the same one.
    /// AppModel fills it in; it starts as `name`.
    var displayName: String
    let redirectURIs: [String]
    let issuer: String?
    let resource: String?
    let scopes: [String]
    let createdAt: Date
    let lastAuthorizedAt: Date
    let activeAccessTokens: Int
    let activeRefreshTokens: Int
    let authenticationMethod: ConnectedAppAuthMethod
    let sessionState: ConnectedAppSessionState

    init(
        id: String,
        trustID: String,
        name: String,
        redirectURIs: [String],
        issuer: String?,
        resource: String?,
        scopes: [String],
        createdAt: Date,
        lastAuthorizedAt: Date,
        activeAccessTokens: Int,
        activeRefreshTokens: Int,
        authenticationMethod: ConnectedAppAuthMethod = .none,
        sessionState: ConnectedAppSessionState = .active
    ) {
        self.id = id
        self.trustID = trustID
        self.name = name
        self.displayName = name
        self.redirectURIs = redirectURIs
        self.issuer = issuer
        self.resource = resource
        self.scopes = scopes
        self.createdAt = createdAt
        self.lastAuthorizedAt = lastAuthorizedAt
        self.activeAccessTokens = activeAccessTokens
        self.activeRefreshTokens = activeRefreshTokens
        self.authenticationMethod = authenticationMethod
        self.sessionState = sessionState
    }
}

/// One argument of a tool call waiting for approval, complete and in the form
/// the tool will receive. The owner approves what is shown, so nothing here is
/// shortened; `displayValue` only makes invisible characters visible.
struct ToolCallApprovalArgument: Hashable, Sendable, Identifiable {
    let name: String
    let value: String

    var id: String { name }

    init(name: String, value: ToolArgumentValue) {
        self.name = name
        switch value {
        case .string(let string):
            self.value = string
        case .stringArray(let items):
            self.value = Self.commandLine(items)
        case .json(let json):
            let data = try? JSONSerialization.checkedData(
                withJSONObject: json.anyValue,
                options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
            )
            self.value = data.map { String(decoding: $0, as: UTF8.self) } ?? "<unreadable value>"
        }
    }

    /// The value with control, invisible, and blank characters written as
    /// `\u{...}` escapes, so a carriage return, a zero-width character, a
    /// right-to-left override, or a run of blanks cannot disguise or hide
    /// what will run. Line breaks and tabs stay as they are.
    var displayValue: String {
        Self.writingOutHidden(value, keepingLayout: true)
    }

    /// The name on one line with nothing hidden. A bridged tool's argument
    /// names come from the app, and a name such as "No arguments" followed by
    /// line breaks must not pass for the card's own text.
    var displayName: String {
        Self.writingOutHidden(name, keepingLayout: false)
    }

    /// Hidden means a character that draws as nothing or changes how its
    /// neighbors draw: controls, formatting, private and unassigned code
    /// points, every space but the plain one, the characters Unicode marks
    /// ignorable (fillers, joiners, variation selectors), and the blank
    /// braille cell. An emoji keeps the one variation selector after it.
    private static func writingOutHidden(_ text: String, keepingLayout: Bool) -> String {
        var result = ""
        result.reserveCapacity(text.unicodeScalars.count)
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            defer { previous = scalar }
            let isLayout = keepingLayout && (scalar == "\n" || scalar == "\t")
            let isEmojiVariation = scalar.value == 0xFE0F && previous?.properties.isEmoji == true
            var isHidden: Bool
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                isHidden = true
            case .spaceSeparator:
                isHidden = scalar != " "
            default:
                isHidden = scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800
            }
            if isHidden && !isLayout && !isEmojiVariation {
                result += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// A list of separate command-line items on one line. An item that is
    /// empty or contains anything beyond plain word characters is quoted, so
    /// `["a b"]` and `["a", "b"]` never look the same.
    static func commandLine(_ items: [String]) -> String {
        let plain = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_@%+=:,./-")
        return items.map { item in
            if !item.isEmpty, item.unicodeScalars.allSatisfy(plain.contains) {
                return item
            }
            let data = try? JSONSerialization.checkedData(
                withJSONObject: item,
                options: [.fragmentsAllowed, .withoutEscapingSlashes]
            )
            return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        .joined(separator: " ")
    }
}

struct ToolCallApprovalRequest: Identifiable, Hashable, Sendable {
    enum State: String, Sendable {
        case pending
        case approved
        case denied
        case expired
    }

    let id: UUID
    let clientID: String?
    let clientTrustID: String?
    let clientName: String?
    let toolID: String
    let toolName: String
    /// Exact tool authority presented when this approval was requested.
    /// OAuth/session identity is deliberately not part of this digest.
    let toolSecurityFingerprint: String
    let capability: ToolCapability
    let approvalPolicy: ToolApprovalPolicy
    /// True for a tool that passes any arguments through to its program. Its
    /// capability label then describes intent only, and the card says so.
    let isFlexibleCommand: Bool
    /// Where the call goes when the tool's server is not on this Mac, read
    /// from its address (`ToolDefinition.mcpBridgeRemoteHost`).
    let remoteHost: String?
    let arguments: [ToolCallApprovalArgument]
    let createdAt: Date
    var state: State

    init(
        id: UUID,
        clientID: String? = nil,
        clientTrustID: String? = nil,
        clientName: String? = nil,
        toolID: String,
        toolName: String,
        toolSecurityFingerprint: String = "",
        capability: ToolCapability,
        approvalPolicy: ToolApprovalPolicy = .standard,
        isFlexibleCommand: Bool = false,
        remoteHost: String? = nil,
        arguments: [ToolCallApprovalArgument] = [],
        createdAt: Date,
        state: State
    ) {
        self.id = id
        self.clientID = clientID
        self.clientTrustID = clientTrustID
        self.clientName = clientName
        self.toolID = toolID
        self.toolName = toolName
        self.toolSecurityFingerprint = toolSecurityFingerprint
        self.capability = capability
        self.approvalPolicy = approvalPolicy
        self.isFlexibleCommand = isFlexibleCommand
        self.remoteHost = remoteHost
        self.arguments = arguments
        self.createdAt = createdAt
        self.state = state
    }

    var stateTitle: String {
        switch state {
        case .pending: "Pending"
        case .approved: "Approved"
        case .denied: "Denied"
        case .expired: "Expired"
        }
    }

    /// A one-line digest for history rows. Never the basis of an approval:
    /// the approval card shows `arguments` in full.
    var argumentsSummary: String {
        arguments
            .map { "\($0.name)=\($0.displayValue.replacing("\n", with: " "))" }
            .joined(separator: " ")
    }
}

enum FullDiskAccessState: Equatable, Sendable {
    case unknown
    case checking
    case ready
    case required
    case confirmationRequired
    case helperOpened
    case failed(String)

    var title: String {
        switch self {
        case .unknown: "Unknown"
        case .checking: "Checking"
        case .ready: "Ready"
        case .required: "Required"
        case .confirmationRequired: "Confirm Setup"
        case .helperOpened: "Helper Opened"
        case .failed: "Failed"
        }
    }
}

/// The result of actually trying to read protected data, never a guess at
/// System Settings rows (macOS does not let apps read that list).
enum FullDiskAccessTargetAccessState: Equatable, Sendable {
    /// Not probed yet.
    case unknown
    /// A probe read protected data successfully from this target's context.
    case working
    /// A probe ran and macOS denied the protected read.
    case blocked
}

/// Something the owner adds to Full Disk Access in System Settings. That is
/// MacRemote.app: macOS gives the tools it starts the same access.
struct FullDiskAccessTarget: Identifiable, Equatable, Sendable {
    var id: String { path }
    let title: String
    let path: String
    let subtitle: String
    var accessState: FullDiskAccessTargetAccessState

    init(
        title: String,
        path: String,
        subtitle: String,
        accessState: FullDiskAccessTargetAccessState = .unknown
    ) {
        self.title = title
        self.path = path
        self.subtitle = subtitle
        self.accessState = accessState
    }
}

struct FullDiskAccessReport: Equatable, Sendable {
    var state: FullDiskAccessState = .unknown
    var detail: String = "Check Full Disk Access before sharing tools that use protected local data."
    var targets: [FullDiskAccessTarget] = []
    var requiresManualConfirmation = false
    var confirmationSignature: String?
    var automaticChecksPassed = false

    var isReady: Bool {
        state == .ready
    }
}

struct FullDiskAccessPrompt: Identifiable, Equatable, Sendable {
    enum Reason: String, Sendable {
        case serverStart
        case manualCheck

        var title: String {
            "Full Disk Access needed"
        }

        var detail: String {
            switch self {
            case .serverStart:
                "Some shared tools need Full Disk Access before the server can start. Add MacRemote below, then relaunch and check again."
            case .manualCheck:
                "Some shared tools need Full Disk Access. MacRemote starts them, so add MacRemote below, then relaunch and check again."
            }
        }
    }

    let id = UUID()
    let reason: Reason
}

enum MacOSPrivacyAccessState: Equatable, Sendable {
    case unknown
    case checking
    case ready
    case required([ToolPermissionRequirement])
    case failed(String)

    var title: String {
        switch self {
        case .unknown: "Unknown"
        case .checking: "Checking"
        case .ready: "Ready"
        case .required: "Required"
        case .failed: "Failed"
        }
    }
}

struct MacOSPrivacyAccessReport: Equatable, Sendable {
    var state: MacOSPrivacyAccessState = .unknown
    var detail: String = "Check Privacy Permissions before sharing tools that use protected app data."
    var checkedRequirements: [ToolPermissionRequirement] = []

    var isReady: Bool {
        state == .ready
    }
}

enum ReadinessStatus: String, Equatable, Sendable {
    case ready
    case checking
    case warning
    case blocked
    /// Not a problem — a step the user simply hasn't reached yet (server not
    /// started, tunnel not opened). Renders calm/neutral, never alarming red.
    case waiting

    var title: String {
        switch self {
        case .ready: "Ready"
        case .checking: "Checking"
        case .warning: "Warning"
        case .blocked: "Blocked"
        case .waiting: "Waiting"
        }
    }
}

/// One row of the Connection page's Readiness list.
struct ReadinessCheck: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let status: ReadinessStatus
    let detail: String
    /// False when no shared tool depends on this check, so "ready" means
    /// "nothing to do" rather than "access granted".
    var isNeeded = true
}

struct ToolExposureSummary: Equatable, Sendable {
    let total: Int
    let readOnly: Int
    let write: Int
    let destructive: Int
    let builtIn: Int
    let custom: Int
    let genericAdapters: Int
    let nonReadOnlyToolNames: [String]

    init(tools: [ToolDefinition]) {
        total = tools.count
        // "Read-only" here means "runs without asking", which excludes a
        // Flexible Command whatever its label says.
        readOnly = tools.filter { !$0.asksBeforeRunning }.count
        write = tools.filter { $0.capability == .write }.count
        destructive = tools.filter { $0.capability == .destructive }.count
        builtIn = tools.filter { $0.origin == .builtIn }.count
        custom = tools.filter { $0.origin == .userDefined }.count
        genericAdapters = tools.filter(\.isGenericCLIAdapter).count
        nonReadOnlyToolNames = tools
            .filter(\.asksBeforeRunning)
            .map(\.name)
            .sorted()
    }

    var gatedToolCount: Int {
        total - readOnly
    }

    var capabilityDescription: String {
        "\(readOnly) read-only, \(gatedToolCount) \(gatedToolCount == 1 ? "asks" : "ask") first"
    }

    /// Canonical rewrite #1 (GUIDELINES §4.4) with live counts: what a public
    /// link exposes. Each caller appends its own closing sentence.
    var publicLinkSentence: String {
        "This creates a public link to your shared tools — not to your whole Mac. \(counted(total, "tool")) will be reachable: \(readOnly) read-only, \(gatedToolCount) that \(gatedToolCount == 1 ? "asks" : "ask") you before running."
    }
}

/// The Always Allow arithmetic behind one app card — badge, bulk verb, and the
/// consent copy that quotes counts. It lives here rather than inside the view so
/// tests can pin it: every number is derived from the tools passed in, and the
/// "asks every time" set follows each tool's own policy instead of a count
/// somebody typed into a string.
struct AppToolPolicySummary: Equatable, Sendable {
    let sharedCount: Int
    /// Shared tools this app runs without asking: every tool that never asks
    /// (D79), plus each one that asks first and holds a grant.
    let allowedSharedCount: Int
    /// Shared tools that ask first and that the catalog marks every-call — the
    /// risky set an Allow All sweeps up, counted whether or not the owner has
    /// since granted them. A tool that refuses Always Allow is not in it.
    let riskySharedCount: Int
    /// Shared tools that refuse Always Allow (SPEC D90): they ask on every
    /// call, for every app, and no bulk verb changes that.
    let refusingSharedCount: Int
    /// Shared tools that really do stop for approval on every run: the risky
    /// ones holding no grant, plus every one that refuses a grant.
    let asksEveryTimeCount: Int
    /// Shared tools that ask first, the ones refusing a grant included.
    let asksFirstSharedCount: Int

    init(sharedTools: [ToolDefinition], allowedToolIDs: Set<String>) {
        sharedCount = sharedTools.count
        asksFirstSharedCount = sharedTools.count(where: \.asksBeforeRunning)
        allowedSharedCount = sharedTools.count {
            !$0.asksBeforeRunning || (!$0.refusesAlwaysAllow && allowedToolIDs.contains($0.id))
        }
        refusingSharedCount = sharedTools.count(where: \.refusesAlwaysAllow)
        let risky = sharedTools.filter { $0.asksBeforeRunning && $0.approvalPolicy == .everyCall && !$0.refusesAlwaysAllow }
        riskySharedCount = risky.count
        asksEveryTimeCount = risky.count { !allowedToolIDs.contains($0.id) } + refusingSharedCount
    }

    /// The badge's tooltip. It says nothing runs without asking only when no
    /// shared tool does, read-only ones included.
    func badgeHelp(clientName: String) -> String {
        guard asksEveryTimeCount > 0 else {
            return allowedSharedCount == 0
                ? "Nothing runs without asking yet. Turn Always Allow on for a tool to change that."
                : "\(clientName) runs \(allowedSharedCount) of \(counted(sharedCount, "shared tool")) without asking."
        }
        let asking = asksEveryTimeCount - refusingSharedCount
        let locked = refusingSharedCount == 0
            ? ""
            : "\(counted(refusingSharedCount, "shared tool")) that \(refusingSharedCount == 1 ? "changes" : "change") your skills \(refusingSharedCount == 1 ? "asks" : "ask") every time, for every app."
        guard asking > 0 else { return locked }
        let grantable = "\(counted(asking, "shared tool")) \(asking == 1 ? "asks" : "ask") every time by default. Turning Always Allow on for \(asking == 1 ? "it" : "one of them") stops the asking."
        return locked.isEmpty ? grantable : grantable + " " + locked
    }

    /// Every shared tool that can run without asking already does, so the
    /// bulk verb has nothing left to do and state takes its place. Reachable
    /// for any mix of policies — an every-call tool holding an explicit grant
    /// counts like any other; one that refuses Always Allow is left out, so
    /// this is also true when every shared tool refuses and none is allowed.
    var allSharedToolsAllowed: Bool {
        sharedCount > 0 && allowedSharedCount + refusingSharedCount == sharedCount
    }

    /// Chips may use "9/12" (GUIDELINES §4.1.11). The tail only appears while
    /// tools genuinely still ask, so granting them retires it.
    var badgeText: String {
        let allowed = "\(allowedSharedCount)/\(sharedCount) Always Allowed"
        guard asksEveryTimeCount > 0 else { return allowed }
        return "\(allowed) · \(asksEveryTimeCount) ask every time"
    }
}
