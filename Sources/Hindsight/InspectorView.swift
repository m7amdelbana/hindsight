import HindsightCore
import SwiftUI

/// The session panel: when, where, which models, how many tokens, which files
/// changed and which commands ran.
struct InspectorView: View {
    @Bindable var model: AppModel
    @State private var showAllCommands = false
    @State private var showAllFiles = false

    var body: some View {
        if let current = model.current {
            let stats = model.stats ?? SessionStats()
            List {
                Section("Session") {
                    row("Started", date(stats.start ?? current.start))
                    row("Last activity", date(stats.end ?? current.end))
                    row("Duration", duration(stats.duration))
                    row("Prompts", "\(stats.prompts)")
                    row("Replies", "\(stats.replies)")
                    row("Tool calls", stats.toolErrors > 0 ? "\(stats.toolCalls) (\(stats.toolErrors) failed)" : "\(stats.toolCalls)")
                    if stats.subagents > 0 { row("Subagents", "\(stats.subagents)") }
                    row("Tool", stats.format.displayName)
                    if let version = stats.version { row("Version", version) }
                }

                Section("Project") {
                    if let cwd = stats.cwd ?? current.cwd {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((cwd as NSString).lastPathComponent).font(.body.weight(.medium))
                            Text((cwd as NSString).abbreviatingWithTildeInPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(3)
                        }
                    }
                    if !stats.branches.isEmpty {
                        row("Branch", stats.branches.joined(separator: ", "), mono: true)
                    }
                    row("Session ID", stats.sessionId ?? current.sessionId, mono: true)
                    if let command = model.resumeCommand {
                        Button {
                            model.copyResumeCommand()
                        } label: {
                            Label("Copy Resume Command", systemImage: "terminal")
                        }
                        .help(command)
                    }
                }

                if !stats.models.isEmpty {
                    Section(stats.models.count == 1 ? "Model" : "Models") {
                        ForEach(stats.models, id: \.self) { name in
                            Text(name).font(.callout.monospaced()).textSelection(.enabled)
                        }
                    }
                }

                Section("Tokens") {
                    let usage = stats.usage
                    row("Input", tokens(usage.input))
                    row("Output", tokens(usage.output))
                    row("Cache read", tokens(usage.cacheRead))
                    if stats.format == .claudeCode { row("Cache write", tokens(usage.cacheWrite)) }
                    if usage.reasoning > 0 { row("Reasoning", tokens(usage.reasoning)) }
                    row("Total", tokens(usage.total), bold: true)
                    if let subagents = model.subagentUsage {
                        row("Subagents (\(subagents.count))", tokens(subagents.usage.total))
                            .help("Tokens used by the subagents' own conversations, not included above")
                    }
                }

                Section {
                    if stats.files.isEmpty {
                        Text("No files were changed").foregroundStyle(.secondary)
                    }
                    let files = showAllFiles ? stats.files : Array(stats.files.prefix(40))
                    ForEach(files) { file in
                        Button {
                            model.jumpToItem(file.firstItem)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.text")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text((file.path as NSString).lastPathComponent)
                                        .lineLimit(1)
                                    Text(relative(file.path, to: stats.cwd))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                Spacer(minLength: 4)
                                Text("\(file.count)×")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(file.path)\nChanged \(file.count) time\(file.count == 1 ? "" : "s"). Click to see the first change.")
                    }
                    if stats.files.count > 40 && !showAllFiles {
                        Button("Show all \(stats.files.count)") { showAllFiles = true }
                            .buttonStyle(.link)
                    }
                } header: {
                    Text("Files changed (\(stats.files.count))")
                }

                Section {
                    if stats.commands.isEmpty {
                        Text("No commands were run").foregroundStyle(.secondary)
                    }
                    let commands = showAllCommands ? stats.commands : Array(stats.commands.prefix(60))
                    ForEach(commands) { command in
                        Button {
                            model.jumpToItem(command.item)
                        } label: {
                            Text(command.command.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.caption.monospaced())
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(command.command)
                    }
                    if stats.commands.count > 60 && !showAllCommands {
                        Button("Show all \(stats.commands.count)") { showAllCommands = true }
                            .buttonStyle(.link)
                    }
                } header: {
                    Text("Commands run (\(stats.commands.count))")
                }

                Section("Transcript") {
                    row("Size", ByteCountFormatter.string(fromByteCount: current.fileSize, countStyle: .file))
                    if stats.unsupported > 0 {
                        row("Unsupported entries", "\(stats.unsupported)")
                            .help("Entries Hindsight doesn't know how to show. They are skipped or shown as a small row.")
                    }
                    Button {
                        model.revealInFinder()
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: model.current?.id) {
                showAllFiles = false
                showAllCommands = false
            }
        } else {
            ContentUnavailableView("No Session", systemImage: "info.circle", description: Text("Choose a session to see its details."))
        }
    }

    private func row(_ title: String, _ value: String, mono: Bool = false, bold: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .callout.monospaced() : .callout)
                .fontWeight(bold ? .semibold : .regular)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func date(_ seconds: Double?) -> String {
        guard let seconds else { return "—" }
        return Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened)
    }

    private func duration(_ seconds: Double?) -> String {
        guard let seconds else { return "—" }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.day, .hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? "—"
    }

    private func tokens(_ count: Int) -> String {
        count.formatted(.number)
    }

    private func relative(_ path: String, to cwd: String?) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        if let cwd, folder == cwd { return "project root" }
        if let cwd, folder.hasPrefix(cwd + "/") { return String(folder.dropFirst(cwd.count + 1)) }
        return (folder as NSString).abbreviatingWithTildeInPath
    }
}
