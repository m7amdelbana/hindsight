import HindsightCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 360)
        } content: {
            Group {
                if model.searchText.trimmingCharacters(in: .whitespaces).count >= 2 {
                    SearchResultsView(model: model)
                } else {
                    SessionListView(model: model)
                }
            }
            .navigationSplitViewColumnWidth(min: 250, ideal: 320, max: 480)
        } detail: {
            ConversationView(model: model)
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search all sessions")
        .navigationTitle(model.windowTitle)
        .navigationSubtitle(model.windowSubtitle)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if url.pathExtension.lowercased() == "jsonl" {
                            model.openTranscriptFile(url)
                        } else {
                            model.useFolder(url)
                        }
                    }
                }
            }
            return true
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 900, minHeight: 500)
    }
}

struct ConversationView: View {
    @Bindable var model: AppModel

    var body: some View {
        ZStack {
            ConversationWebView(controller: model.conversation)
                .opacity(model.current == nil ? 0 : 1)
            if model.current == nil {
                placeholder
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if model.isFindVisible {
                    FindBar(model: model)
                }
                if model.isLoading {
                    ProgressView(value: model.loadProgress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .tint(.accentColor)
                        .frame(height: 3)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    .padding(.bottom, 18)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.notice)
        .inspector(isPresented: inspectorPresented) {
            InspectorView(model: model)
                .inspectorColumnWidth(min: 230, ideal: 290, max: 420)
        }
        .toolbar { ConversationToolbar(model: model) }
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { model.showInspector && model.current != nil },
            set: { model.showInspector = $0 }
        )
    }

    @ViewBuilder
    private var placeholder: some View {
        if model.hasScanned && model.sessions.isEmpty {
            WelcomeView(model: model)
        } else if !model.hasScanned {
            ProgressView("Reading transcripts…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No Session Selected", systemImage: "text.bubble")
            } description: {
                Text("Choose a session to read it.")
            }
        }
    }
}

private struct ConversationToolbar: ToolbarContent {
    @Bindable var model: AppModel

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isLive {
                Label("Live", systemImage: "dot.radiowaves.left.and.right")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .help("This session is still being written; new messages appear as they arrive.")
            }
            Button { model.jumpToLatest() } label: {
                Label("Jump to Latest", systemImage: "arrow.down.to.line")
            }
            .help("Jump to Latest (⌘↓)")
            .disabled(model.current == nil)

            Button { model.copyResumeCommand() } label: {
                Label("Copy Resume Command", systemImage: "terminal")
            }
            .help("Copy Resume Command: \(model.resumeCommand ?? "only for Claude Code sessions")")
            .disabled(model.resumeCommand == nil)

            Button { model.exportMarkdown() } label: {
                Label("Export as Markdown", systemImage: "square.and.arrow.up")
            }
            .help("Export as Markdown…")
            .disabled(model.current == nil)

            Button { model.revealInFinder() } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .help("Reveal the Transcript in Finder")
            .disabled(model.current == nil)

            Button { model.showInspector.toggle() } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help(model.showInspector ? "Hide Session Details" : "Show Session Details")
        }
    }
}

struct WelcomeView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Hindsight")
                .font(.system(size: 26, weight: .semibold))
            Text(model.usesDefaultRoots
                 ? "No Claude Code or Codex sessions were found on this Mac."
                 : "No transcripts were found in \(model.rootsDescription).")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                model.showChooseFolderPanel()
            } label: {
                Text("Choose Folder…").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 6)
            if !model.usesDefaultRoots {
                Button("Use the Default Locations") { model.useDefaultLocations() }
                    .buttonStyle(.link)
            }
            Text("Hindsight reads ~/.claude/projects and ~/.codex/sessions, or any folder you choose.")
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct FindBar: View {
    @Bindable var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Find in conversation", text: $model.findText)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit { model.findNext() }
                        .onChange(of: model.findText) { model.findNext() }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .frame(maxWidth: 320)

                if model.findNotFound {
                    Text("Not found")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                ControlGroup {
                    Button { model.findNext(backwards: true) } label: {
                        Image(systemName: "chevron.up")
                    }
                    .help("Previous Match (⇧⌘G)")
                    Button { model.findNext() } label: {
                        Image(systemName: "chevron.down")
                    }
                    .help("Next Match (⌘G)")
                }
                .frame(width: 64)
                .disabled(model.findText.isEmpty)
                Button("Done") { model.hideFind() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
        }
        .background(.bar)
        .onAppear { focused = true }
        .onChange(of: model.findFocusRequest) { focused = true }
    }
}
