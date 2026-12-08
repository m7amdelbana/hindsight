import HindsightCore
import SwiftUI

/// Projects, and where the transcripts are read from.
struct SidebarView: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.sidebarSelection) {
            Section {
                Label {
                    HStack {
                        Text("All Sessions")
                        Spacer()
                        countBadge(model.sessions.count)
                    }
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .tag(SidebarSelection.all)
            }

            Section("Projects") {
                ForEach(model.projects) { project in
                    Label {
                        HStack {
                            Text(project.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            countBadge(project.sessions.count)
                        }
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .help(project.path ?? project.id)
                    .tag(SidebarSelection.project(project.id))
                    .contextMenu {
                        if let path = project.path {
                            Button("Copy Project Path") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(path, forType: .string)
                            }
                            Button("Reveal Project Folder in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                            .disabled(!FileManager.default.fileExists(atPath: path))
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SourcesFooter(model: model)
        }
        .overlay {
            if model.isScanning && !model.hasScanned {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
    }
}

private struct SourcesFooter: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Image(systemName: model.usesDefaultRoots ? "internaldrive" : "folder.badge.gearshape")
                    .foregroundStyle(.secondary)
                Text(model.usesDefaultRoots ? "Default locations"
                     : model.roots.count > 1 ? "\(model.roots.count) folders" : model.roots.first?.lastPathComponent ?? "Folder")
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.rootsDescription)
                Spacer(minLength: 4)
                Menu {
                    Button("Choose Folder…") { model.showChooseFolderPanel() }
                    Button("Use the Default Locations") { model.useDefaultLocations() }
                        .disabled(model.usesDefaultRoots)
                    Divider()
                    Text(model.rootsDescription)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Where Hindsight reads transcripts from")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

/// The sessions of the selected project (or all of them), newest first.
struct SessionListView: View {
    @Bindable var model: AppModel

    var body: some View {
        let sessions = model.visibleSessions
        let showsProject = model.selectedProject == nil
        List(selection: $model.selectedSessionID) {
            ForEach(sessions) { summary in
                SessionRow(summary: summary, showsProject: showsProject)
                    .tag(summary.id)
                    .contextMenu { SessionMenu(model: model, summary: summary) }
            }
        }
        .listStyle(.inset)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundStyle(.secondary)
                    TextField("Filter sessions", text: $model.sessionFilter)
                        .textFieldStyle(.plain)
                    if !model.sessionFilter.isEmpty {
                        Button {
                            model.sessionFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear the filter")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                Divider()
            }
            .background(.bar)
        }
        .overlay {
            if sessions.isEmpty && model.hasScanned {
                if model.sessionFilter.isEmpty {
                    ContentUnavailableView("No Sessions", systemImage: "text.bubble")
                } else {
                    ContentUnavailableView.search(text: model.sessionFilter)
                }
            }
        }
    }
}

struct SessionRow: View {
    let summary: SessionSummary
    var showsProject = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(summary.title)
                .font(.body)
                .lineLimit(2)
                .truncationMode(.tail)
            HStack(spacing: 5) {
                Text(RelativeDay.string(for: summary.lastActivity))
                if showsProject {
                    Text("·")
                    Text(summary.projectName).lineLimit(1)
                }
                Text("·")
                Text("\(summary.messageCount) messages")
                if let model = summary.model {
                    Text("·")
                    Text(ModelName.short(model)).lineLimit(1)
                }
                if summary.format == .codex {
                    Text("Codex")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 3)
        .help(summary.title)
    }
}

struct SessionMenu: View {
    let model: AppModel
    let summary: SessionSummary

    var body: some View {
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([summary.url])
        }
        Button("Copy Session ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(summary.sessionId, forType: .string)
        }
        if summary.format == .claudeCode {
            Button("Copy Resume Command") {
                var command = "claude --resume \(summary.sessionId)"
                if let cwd = summary.cwd {
                    command = "cd '\(cwd.replacingOccurrences(of: "'", with: "'\\''"))' && " + command
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
            }
        }
    }
}

/// Results of searching the text of every session.
struct SearchResultsView: View {
    @Bindable var model: AppModel

    var body: some View {
        List {
            ForEach(model.searchResults) { group in
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.session.title)
                            .font(.headline)
                            .lineLimit(2)
                        Text("\(group.session.projectName) · \(RelativeDay.string(for: group.session.lastActivity))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(group.hits) { hit in
                        Button {
                            model.openHit(hit)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: hit.role == "user" ? "person.fill" : "sparkle")
                                    .font(.caption)
                                    .foregroundStyle(hit.role == "user" ? Color.accentColor : Color.purple)
                                    .frame(width: 12)
                                HighlightedText(text: hit.snippet, query: model.searchText)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Open the session at this message")
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .listStyle(.inset)
        .overlay {
            if model.isSearching && model.searchResults.isEmpty {
                ProgressView("Searching…")
            } else if !model.isSearching && model.searchResults.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            }
        }
    }
}

/// Shows `text` with each occurrence of `query` in bold.
struct HighlightedText: View {
    let text: String
    let query: String

    var body: some View {
        Text(attributed)
    }

    private var attributed: AttributedString {
        var result = AttributedString(text)
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return result }
        var searchStart = result.startIndex
        while let range = result[searchStart...].range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
            result[range].inlinePresentationIntent = .stronglyEmphasized
            result[range].foregroundColor = .primary
            searchStart = range.upperBound
        }
        return result
    }
}

enum RelativeDay {
    static func string(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day,
           days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

enum ModelName {
    /// `claude-sonnet-4-5-20250929` → `sonnet-4-5`.
    static func short(_ model: String) -> String {
        var name = model
        if name.hasPrefix("claude-") { name.removeFirst("claude-".count) }
        if let range = name.range(of: #"-\d{8}$"#, options: .regularExpression) { name.removeSubrange(range) }
        return name
    }
}
