import AppKit
import SwiftUI

struct MCPManualSetup: View {
    private enum Format: String, CaseIterable, Identifiable {
        case fields = "Command"
        case json = "JSON"
        case toml = "TOML"

        var id: Self { self }
    }

    let configuration: MCPConfiguration
    let palette: Palette
    @ViewState private var format: Format = .fields
    @ViewState private var feedback = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("In your chatbot’s MCP settings, add a local server using standard I/O (stdio).")
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Configuration format", selection: $format) {
                ForEach(Format.allCases) { option in Text(option.rawValue).tag(option) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: format) { _, _ in feedback = "" }

            switch format {
            case .fields:
                VStack(alignment: .leading, spacing: 10) {
                    field("Server name", value: MCPConfiguration.name)
                    field("Command", value: configuration.command)
                    field("Arguments", value: configuration.arguments.joined(separator: " "))
                }
            case .json, .toml:
                if let snippet = try? format == .json ? configuration.json() : configuration.toml() {
                    snippetPanel(snippet, format: format)
                } else {
                    Text("Use the Command tab to copy the connection details.").foregroundStyle(palette.muted)
                }
            }

            HStack {
                Text("Keep Fieldnote open with Local MCP turned on.")
                    .foregroundStyle(palette.muted)
                Spacer(minLength: 8)
                if !feedback.isEmpty {
                    Text(feedback)
                        .foregroundStyle(palette.accent)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .font(.system(size: 11.5))
        }
    }

    private func field(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11.5, weight: .semibold))
            HStack(spacing: 8) {
                Text(value)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    copy(value, label: title)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Copy \(title)")
                .accessibilityLabel("Copy \(title)")
            }
            .padding(7)
            .background(palette.list, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func snippetPanel(_ snippet: String, format: Format) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(format == .json ? "Add the fieldnote entry to your client’s mcpServers section."
                                 : "Add this table to your client’s TOML configuration.")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.muted)
            ScrollView([.horizontal, .vertical]) {
                Text(snippet)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(10)
            }
            .frame(height: format == .json ? 165 : 82)
            .background(palette.list, in: RoundedRectangle(cornerRadius: 6))

            Button("Copy \(format.rawValue)") { copy(snippet, label: format.rawValue) }
        }
    }

    private func copy(_ value: String, label: String) {
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        feedback = clipboard.setString(value, forType: .string) ? "\(label) copied" : "Copy failed"
    }
}
