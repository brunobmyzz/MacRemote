import SwiftUI

/// One of Federico's CLIs that ships its own MCP server, with its Add or
/// Update button. The Library's Presets, Bundles, and Found on This Mac tabs
/// and the Tools page's Federico Viticci source all draw this same row
/// (SPEC D86), so the button waits and the import error shows the same way
/// on each: the button is off while any first-party import runs or waits,
/// and the provider's last failed Add or Update shows under the row. Where
/// its tools come from is said once, by `provenanceNote` under the list.
struct FirstPartyProviderRow: View {
    @Environment(AppModel.self) private var appModel

    let provider: FirstPartyMCPProvider

    var body: some View {
        let imported = appModel.importedFirstPartyMCPTools(for: provider)
        let candidate = appModel.firstPartyMCPCandidate(for: provider)
        let isImporting = appModel.isImportingLocalMCPServer(candidateID: candidate?.id)
        let probedCount = candidate?.probe?.tools.count

        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
                Image(systemName: provider.category.iconSystemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack(spacing: Space.s2) {
                        Text(provider.name)
                            .font(TypeRamp.cardTitle)
                        Text("MCP server")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let summary = summary(importedCount: imported.count, probedCount: probedCount) {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .countText()
                    }
                }

                Spacer()

                if isImporting {
                    ProgressView()
                        .controlSize(.small)
                }

                Button(imported.isEmpty ? "Add \(provider.name)" : "Update") {
                    appModel.importFirstPartyMCPProvider(provider, intent: imported.isEmpty ? .add : .update)
                }
                .controlSize(.small)
                .disabled(appModel.hasPendingFirstPartyImports)
            }

            if let error = appModel.firstPartyImportErrors[provider.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .padding(.leading, 20 + Space.s3)
            }
        }
    }

    private func summary(importedCount: Int, probedCount: Int?) -> String? {
        if importedCount > 0 {
            return "\(counted(importedCount, "tool")) added"
        }
        if let probedCount {
            return "\(counted(probedCount, "tool")) available"
        }
        return nil
    }

    /// Said once under a list of these rows, never on each row.
    static var provenanceNote: some View {
        Text("Each one's tools come from its own MCP server and match the installed version.")
            .font(TypeRamp.truthNote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
