import SwiftUI

/// Add MCP Server… (D94, D103): an MCP server the owner adds in MacRemote
/// instead of in another app's config. It is a command MacRemote starts, or
/// an address, on the web or on this Mac, with the way MacRemote gets in.
/// `AppModel.addMCPServer` writes it to MacRemote's own list, rescans, and
/// imports it; the Tools page then opens its page.
struct AddMCPServerSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    private enum Kind: String, CaseIterable, Identifiable {
        case command
        case address

        var id: String { rawValue }

        var title: String {
            switch self {
            case .command: "Command"
            case .address: "Address"
            }
        }
    }

    /// The sheet's input, read the way the list stores it. `server` is set
    /// only when every field is complete and valid.
    private struct Reading {
        var server: AddedMCPServers.Server?
        var commandItems: [String] = []
        var commandProblem: String?
        var environmentProblem: String?
        var addressProblem: String?
    }

    @State private var name = ""
    @State private var kind: Kind
    @State private var commandLine = ""
    @State private var environmentText = ""
    @State private var address = ""
    @State private var signIn = MCPServerSignInOptions()
    @State private var existingNames: [String] = []
    @State private var error: String?

    /// `startsWithAddress` is for the Remote page, whose servers all have one.
    init(startsWithAddress: Bool = false) {
        _kind = State(initialValue: startsWithAddress ? .address : .command)
    }

    var body: some View {
        let reading = self.reading
        VStack(alignment: .leading, spacing: Space.s4) {
            Text("Add MCP Server")
                .font(TypeRamp.cardTitle)

            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(kind == .command ? "Memory" : "Notion"))
                        .autocorrectionDisabled()
                    if let nameProblem {
                        FormNote(nameProblem, isProblem: true)
                    }

                    Picker("Kind", selection: $kind) {
                        ForEach(Kind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    FormNote(kind == .command
                        ? "MacRemote starts the server on this Mac with this command when it imports or uses its tools."
                        : "A server on the web, such as Notion's or GitHub's, or one that's already running on this Mac.")
                }

                switch kind {
                case .command:
                    Section {
                        MachineFormField("Command") {
                            TextField("Command", text: $commandLine, prompt: Text("npx -y @modelcontextprotocol/server-memory"))
                        }
                        if let problem = reading.commandProblem {
                            FormNote(problem, isProblem: true)
                        } else if !reading.commandItems.isEmpty {
                            commandPreview(reading.commandItems)
                        } else {
                            FormNote("Paste the command from the server's instructions.")
                        }

                        MachineFormField("Environment") {
                            TextField("Environment", text: $environmentText, prompt: Text("NAME=value"), axis: .vertical)
                                .lineLimit(2...5)
                        }
                        FormNote(
                            reading.environmentProblem
                                ?? "Optional. One NAME=value per line. Stored in MacRemote's server list, which only your account can read.",
                            isProblem: reading.environmentProblem != nil
                        )
                    }
                case .address:
                    Section {
                        MachineFormField("Address") {
                            TextField("Address", text: $address, prompt: Text("https://mcp.notion.com/mcp"))
                        }
                        FormNote(
                            reading.addressProblem
                                ?? "Paste the address from the service's instructions. An address on this Mac may start with http://.",
                            isProblem: reading.addressProblem != nil
                        )
                    }
                    MCPServerSignInFields(options: $signIn)
                }
            }
            .formStyle(.grouped)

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
                Button("Add Server") { add(reading.server) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(!canAdd(reading))
            }
        }
        .padding(Space.s5)
        .frame(width: 520)
        .task {
            existingNames = (try? appModel.addedMCPServerList.names()) ?? []
        }
    }

    // MARK: Pieces

    /// Every item that runs, one chip each, so a space inside quotes or an
    /// empty item is plain to see. There is no shell to change them.
    private func commandPreview(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            FlowLayout(spacing: Space.s1, lineSpacing: Space.s1) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text(item.isEmpty ? "\"\"" : item)
                        .machineText(TypeRamp.machineCaption)
                        .padding(Space.s1)
                        .background(.quaternary.opacity(0.4), in: AppShape.mono)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Runs \(items.joined(separator: ", "))")
            FormNote(
                (items.count == 1 ? "Runs exactly this item." : "Runs exactly these \(items.count) items.")
                    + " There's no shell, so ~ and $NAME stay as typed."
            )
        }
    }

    // MARK: Reading the input

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameProblem: String? {
        guard !trimmedName.isEmpty else { return nil }
        let slug = LocalMCPScanner.stableSlug(trimmedName)
        guard existingNames.contains(where: { LocalMCPScanner.stableSlug($0) == slug }) else { return nil }
        return AddedMCPServers.Problem.duplicateName(trimmedName).localizedDescription
    }

    private var reading: Reading {
        var reading = Reading()
        switch kind {
        case .command:
            var environment: [String: String] = [:]
            do {
                environment = try AddedMCPServers.environment(from: environmentText)
            } catch {
                reading.environmentProblem = error.localizedDescription
            }
            guard !commandLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return reading }
            do {
                reading.commandItems = try AddedMCPServers.commandItems(from: commandLine)
            } catch {
                reading.commandProblem = error.localizedDescription
                return reading
            }
            if reading.environmentProblem == nil {
                reading.server = .command(reading.commandItems, environment: environment)
            }
        case .address:
            guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return reading }
            do {
                let url = try AddedMCPServers.address(from: address, macRemoteAddresses: appModel.macRemoteAddresses)
                if signIn.problem == nil {
                    reading.server = .address(url)
                }
            } catch {
                reading.addressProblem = error.localizedDescription
            }
        }
        return reading
    }

    private func canAdd(_ reading: Reading) -> Bool {
        !trimmedName.isEmpty && nameProblem == nil && reading.server != nil
    }

    private func add(_ server: AddedMCPServers.Server?) {
        guard let server else { return }
        if let failure = appModel.addMCPServer(name: trimmedName, server: server, signIn: signIn) {
            error = failure
        } else {
            dismiss()
        }
    }
}
