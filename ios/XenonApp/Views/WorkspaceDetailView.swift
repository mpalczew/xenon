import SwiftUI
import XenonClient

struct WorkspaceDetailView: View {
    let session: XenonSession
    let workspace: Workspace
    @Binding var selectedTab: TerminalSelection?

    @State private var isLoading = false
    @State private var showTasks = false
    @State private var showWorklist = false

    var body: some View {
        let tabs = session.terminals(for: workspace.id)
        List {
            Section("Terminals") {
                if tabs.isEmpty && !isLoading {
                    Text("No open terminals.")
                        .foregroundStyle(.secondary)
                }
                ForEach(tabs) { tab in
                    Button {
                        selectedTab = TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "terminal")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tab.displayTitle)
                                    .foregroundStyle(.primary)
                                Text(tab.cwd)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            ActivityDotView(dot: tab.dot)
                        }
                    }
                    .listRowBackground(
                        selectedTab == TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID)
                            ? Color.accentColor.opacity(0.14)
                            : nil
                    )
                    .swipeActions(edge: .trailing) {
                        Button("Close", role: .destructive) {
                            Task { try? await session.closeTerminal(workspaceID: workspace.id, tabID: tab.tabID) }
                        }
                    }
                }
            }

            Section("Workspace") {
                Button {
                    showWorklist = true
                } label: {
                    Label("Worklist", systemImage: "checklist")
                }
                Button {
                    showTasks = true
                } label: {
                    Label("Tasks", systemImage: "play.rectangle")
                }
            }
        }
        .navigationTitle(workspace.name)
        .refreshable {
            _ = try? await session.refreshTerminals(workspaceID: workspace.id)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        if let tab = try? await session.createTerminal(workspaceID: workspace.id) {
                            selectedTab = TerminalSelection(workspaceID: workspace.id, tabID: tab.tabID)
                        }
                    }
                } label: {
                    Label("New Terminal", systemImage: "plus")
                }
            }
        }
        .task(id: workspace.id) {
            isLoading = true
            defer { isLoading = false }
            _ = try? await session.refreshTerminals(workspaceID: workspace.id)
        }
        .sheet(isPresented: $showWorklist) {
            NavigationStack {
                WorklistView(session: session, workspace: workspace)
                    .navigationTitle("Worklist")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showWorklist = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showTasks) {
            NavigationStack {
                TasksListView(session: session, workspace: workspace) {
                    showTasks = false
                }
                .navigationTitle("Tasks")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showTasks = false }
                    }
                }
            }
        }
    }
}

struct WorklistView: View {
    let session: XenonSession
    let workspace: Workspace

    @State private var worklist: Worklist?
    @State private var newItemText = ""
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let notice = worklist?.notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let groups = worklist?.groups {
                ForEach(groups) { group in
                    Section(group.label) {
                        ForEach(group.items) { item in
                            worklistRow(item)
                        }
                        if group.place == groups.first?.place {
                            HStack {
                                TextField("Add item…", text: $newItemText)
                                    .onSubmit { addItem(to: group.place) }
                                Button("Add") { addItem(to: group.place) }
                                    .disabled(newItemText.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                    }
                }
            } else if let errorMessage {
                Text(errorMessage).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .refreshable { await load() }
        .task(id: workspace.id) { await load() }
        .safeAreaInset(edge: .bottom) {
            if let token = worklist?.undoToken {
                HStack {
                    Text("Item removed")
                    Spacer()
                    Button("Undo") {
                        Task {
                            if let updated = try? await session.editWorklist(
                                workspaceID: workspace.id,
                                action: .undo(token: token)
                            ) {
                                worklist = updated
                            }
                        }
                    }
                    .bold()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
            }
        }
    }

    @ViewBuilder
    private func worklistRow(_ item: WorklistItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if case .task(let done) = item.status {
                Button {
                    Task {
                        if let updated = try? await session.editWorklist(
                            workspaceID: workspace.id,
                            action: .setDone(itemID: item.id, done: !done)
                        ) {
                            worklist = updated
                        }
                    }
                } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(done ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!item.isEditable)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .strikethrough(item.status == .task(done: true))
                    .foregroundStyle(item.status == .task(done: true) ? .secondary : .primary)
                if !item.details.isEmpty {
                    Text(item.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            if item.isEditable {
                Button("Delete", role: .destructive) {
                    Task {
                        if let updated = try? await session.editWorklist(
                            workspaceID: workspace.id,
                            action: .remove(itemID: item.id)
                        ) {
                            worklist = updated
                        }
                    }
                }
            }
        }
    }

    private func addItem(to place: WorklistGroupID) {
        let title = newItemText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        newItemText = ""
        Task {
            if let updated = try? await session.editWorklist(
                workspaceID: workspace.id,
                action: .add(place: place, title: title)
            ) {
                worklist = updated
            }
        }
    }

    private func load() async {
        do {
            worklist = try await session.fetchWorklist(workspaceID: workspace.id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct TasksListView: View {
    let session: XenonSession
    let workspace: Workspace
    let onRun: () -> Void

    @State private var tasks: [WorkspaceTask] = []
    @State private var loaded = false

    var body: some View {
        List {
            if tasks.isEmpty && loaded {
                Text("No VS Code tasks found in this workspace.")
                    .foregroundStyle(.secondary)
            }
            ForEach(tasks) { task in
                Button {
                    Task {
                        await session.runTask(workspaceID: workspace.id, label: task.label)
                        onRun()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(task.label).font(.body.weight(.medium))
                            if task.isDefault {
                                Text("Default")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                        }
                        if let detail = task.detail, !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(task.command)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let unsupported = task.unsupportedReason {
                            Text(unsupported).font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .disabled(task.unsupportedReason != nil)
            }
        }
        .task(id: workspace.id) {
            tasks = (try? await session.fetchTasks(workspaceID: workspace.id)) ?? []
            loaded = true
        }
    }
}

struct TaskPromptSheet: View {
    let prompt: TaskPrompt
    let onAnswer: (String?) -> Void

    @State private var value: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(prompt.description) {
                    switch prompt.kind {
                    case .text(let isSecret, _):
                        if isSecret {
                            SecureField(prompt.fieldID, text: $value)
                            Text("Sent over your tailnet to the task and never stored on this device.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            TextField(prompt.fieldID, text: $value)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    case .pick(let options, _):
                        ForEach(options) { option in
                            Button {
                                onAnswer(option.value)
                            } label: {
                                HStack {
                                    Text(option.label)
                                    Spacer()
                                    if value == option.value {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(prompt.fieldID)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onAnswer(nil) }
                }
                if case .text = prompt.kind {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("OK") { onAnswer(value) }
                    }
                }
            }
            .onAppear {
                switch prompt.kind {
                case .text(_, let def), .pick(_, let def):
                    value = def ?? ""
                }
            }
        }
    }
}
