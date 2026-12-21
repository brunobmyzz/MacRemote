import SwiftUI

/// How MacRemote gets in to an MCP server at an address (D103): the Sign-in
/// picker and the fields of the chosen way. Add MCP Server… and Sign-In
/// Options… show the same one. It never shows a saved secret: an empty field
/// keeps it.
struct MCPServerSignInFields: View {
    @Environment(AppModel.self) private var appModel

    @Binding var options: MCPServerSignInOptions

    var body: some View {
        Section {
            Picker("Sign-in", selection: $options.method) {
                ForEach(MCPServerSignInOptions.Method.allCases, id: \.self) { method in
                    Text(method.title).tag(method)
                }
            }
            .pickerStyle(.segmented)
            FormNote(explanation)

            switch options.method {
            case .automatic:
                EmptyView()
            case .apiKey:
                apiKeyFields
            case .ownApp:
                ownAppFields
            }
        }
    }

    private var explanation: String {
        switch options.method {
        case .automatic:
            "MacRemote checks the server. If you need to sign in, its page shows Sign In…"
        case .apiKey:
            "For a service that gave you a key or token, as GitHub does. MacRemote keeps it in your Keychain and sends it only to this address."
        case .ownApp:
            "For a service that wants you to create an app in its settings first, such as Slack. MacRemote keeps what you enter in your Keychain."
        }
    }

    @ViewBuilder
    private var apiKeyFields: some View {
        LabeledContent("API Key") {
            SecretField(
                label: "API Key",
                text: $options.apiKey,
                prompt: options.hasSavedAPIKey ? "Saved. Paste a new one to replace it." : "Paste the key",
                inGroupedForm: true
            )
        }
        MachineFormField("Header") {
            TextField("Header", text: $options.apiKeyHeader, prompt: Text(MCPServerAccess.defaultAPIKeyHeader))
        }
        MachineFormField("Prefix") {
            TextField("Prefix", text: $options.apiKeyPrefix, prompt: Text("None"))
        }
        if let mistake {
            FormNote(mistake, isProblem: true)
        } else {
            FormNote("Sent as “\(options.apiKeyHeader): \(options.apiKeyPrefix)YOUR-KEY”. Change Header and Prefix only if the service's instructions say so.")
        }
    }

    @ViewBuilder
    private var ownAppFields: some View {
        LabeledContent("Reply Address") {
            HStack(spacing: Space.s1) {
                Text(MCPUpstreamOAuthOwnClient.redirectURI)
                    .machineText()
                CopyButton(value: MCPUpstreamOAuthOwnClient.redirectURI, help: "Copy Reply Address") {
                    appModel.appendLog(level: .info, "Copied the sign-in reply address.")
                }
            }
        }
        FormNote("When you create the app, the service asks where to send you after you sign in. Give it this address.")
        MachineFormField("Client ID") {
            TextField("Client ID", text: $options.clientID, prompt: Text("From the app you created"))
        }
        LabeledContent("Client Secret") {
            SecretField(
                label: "Client Secret",
                text: $options.clientSecret,
                prompt: options.hasSavedClientSecret ? "Saved. Paste a new one to replace it." : "Optional",
                inGroupedForm: true
            )
        }
        MachineFormField("Permissions") {
            TextField("Permissions", text: $options.permissions, prompt: Text("Optional"))
        }
        FormNote("Leave Permissions empty to ask for the ones the server lists, or enter names from its instructions, separated by spaces.")
    }

    /// A wrong field, in words. A field that is only empty is no mistake yet.
    private var mistake: String? {
        guard let problem = options.problem, problem != .apiKeyMissing else { return nil }
        return problem.localizedDescription
    }
}

extension MCPServerSignInOptions.Method {
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .apiKey: "API Key"
        case .ownApp: "Your Own App"
        }
    }
}

/// Sign-In Options… on the page of a server in MacRemote's own list (D103).
struct MCPServerSignInOptionsSheet: View {
    /// What the sheet opened with.
    struct Request: Identifiable {
        let candidateID: String
        let serverName: String
        let address: String
        let saved: MCPServerSignInOptions

        var id: String { candidateID }
    }

    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    let request: Request
    let onSave: () -> Void

    @State private var options: MCPServerSignInOptions
    @State private var error: String?

    init(request: Request, onSave: @escaping () -> Void) {
        self.request = request
        self.onSave = onSave
        _options = State(initialValue: request.saved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Sign-In Options for \(request.serverName)")
                    .font(TypeRamp.cardTitle)
                Text(request.address)
                    .machineText(TypeRamp.machineCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Form {
                MCPServerSignInFields(options: $options)
            }
            .formStyle(.grouped)

            if options != request.saved {
                FormNote(consequence)
            } else if options.method == .ownApp {
                FormNote("If \(request.serverName) moved its sign-in, save your app again to sign in there.")
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(TypeRamp.rowDetail)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!options.canReplace(request.saved))
            }
        }
        .padding(Space.s5)
        .frame(width: 520)
    }

    /// Always Allow follows how MacRemote gets in, so a key that comes, goes,
    /// or moves to another header makes the tools ask again.
    private var consequence: String {
        func keyHeader(_ options: MCPServerSignInOptions) -> String? {
            options.method == .apiKey ? options.apiKeyHeader : nil
        }
        var sentences = ["Saving signs MacRemote out of \(request.serverName), if it was signed in, and asks for its tools again."]
        if options.method != request.saved.method {
            switch request.saved.method {
            case .automatic: break
            case .apiKey: sentences.append("It also deletes the saved API key.")
            case .ownApp: sentences.append("It also deletes the saved app.")
            }
        }
        if keyHeader(options) != keyHeader(request.saved) {
            sentences.append("Tools set to Always Allow ask again.")
        }
        return sentences.joined(separator: " ")
    }

    private func save() {
        error = appModel.changeMCPServerSignInOptions(candidateID: request.candidateID, to: options)
        if error == nil {
            onSave()
            dismiss()
        }
    }
}

// MARK: - Form pieces shared with Add MCP Server…

/// A row whose label stays in the body font while the typed value is machine
/// text.
struct MachineFormField<Field: View>: View {
    let label: String
    @ViewBuilder let field: Field

    init(_ label: String, @ViewBuilder field: () -> Field) {
        self.label = label
        self.field = field()
    }

    var body: some View {
        LabeledContent(label) {
            field
                .labelsHidden()
                .font(TypeRamp.machineCallout)
                .autocorrectionDisabled()
        }
    }
}

/// A line under a form field: what it is for, or what is wrong with it.
struct FormNote: View {
    let text: String
    let isProblem: Bool

    init(_ text: String, isProblem: Bool = false) {
        self.text = text
        self.isProblem = isProblem
    }

    var body: some View {
        Text(text)
            .font(TypeRamp.truthNote)
            .foregroundStyle(isProblem ? Color.orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
