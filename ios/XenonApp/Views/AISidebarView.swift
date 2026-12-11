import SwiftUI
import XenonClient

struct AISidebarView: View {
    let session: XenonSession
    let workspace: Workspace
    let onOpenFile: (String) -> Void
    let onInsertCommand: (String) -> Void

    @State private var inventory = AIInventory()
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var globalExpanded = false
    @State private var selectedItemID: String?

    private var allItems: [AIItem] {
        inventory.skills + inventory.instructions + inventory.config + inventory.globalSkills
    }

    private var selectedItem: AIItem? {
        if let id = selectedItemID, let found = allItems.first(where: { $0.id == id }) {
            return found
        }
        return allItems.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if isLoading && inventory.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, inventory.isEmpty {
                ContentUnavailableView {
                    Label("Couldn’t Load AI Files", systemImage: "sparkles")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Retry") { Task { await load() } }
                }
            } else if inventory.isEmpty {
                ContentUnavailableView {
                    Label("No AI Files", systemImage: "sparkles")
                } description: {
                    Text("Skills and rules in .agents/, .claude/, or AGENTS.md appear here.")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !inventory.skills.isEmpty {
                            sectionHeader("Skills", count: inventory.skills.count)
                            ForEach(inventory.skills) { item in
                                itemRow(item)
                            }
                        }

                        if !inventory.instructions.isEmpty {
                            sectionHeader("Instructions", count: inventory.instructions.count)
                            ForEach(inventory.instructions) { item in
                                itemRow(item)
                            }
                        }

                        if !inventory.config.isEmpty {
                            sectionHeader("Config", count: inventory.config.count)
                            ForEach(inventory.config) { item in
                                itemRow(item)
                            }
                        }

                        if !inventory.globalSkills.isEmpty {
                            Divider()
                                .padding(.vertical, 6)
                                .padding(.horizontal, 6)
                            Button {
                                globalExpanded.toggle()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: globalExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text("Global (~)")
                                    Spacer()
                                    Text("\(inventory.globalSkills.count)")
                                        .monospacedDigit()
                                        .foregroundStyle(.tertiary)
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if globalExpanded {
                                ForEach(inventory.globalSkills) { item in
                                    itemRow(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 10)
                }
                .refreshable { await load() }

                if let item = selectedItem {
                    Divider()
                    footerBar(for: item)
                }
            }
        }
        .task(id: workspace.id) {
            selectedItemID = nil
            await load()
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(count)")
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 3)
    }

    private func itemRow(_ item: AIItem) -> some View {
        let isSelected = selectedItem?.id == item.id
        let showPath = item.displayPath != item.name
        return VStack(alignment: .leading, spacing: 2) {
            Text(item.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if showPath {
                Text(item.displayPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedItemID = item.id
            onOpenFile(item.path)
        }
        .onTapGesture {
            selectedItemID = item.id
        }
        .contextMenu {
            Button {
                onOpenFile(item.path)
            } label: {
                Label("Open File", systemImage: "doc.text")
            }
            if let cmd = item.command {
                Button {
                    onInsertCommand(cmd)
                } label: {
                    Label("Insert \(cmd)", systemImage: "terminal")
                }
            }
        }
    }

    private func footerBar(for item: AIItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let desc = item.description, !desc.isEmpty {
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 6) {
                Button {
                    onOpenFile(item.path)
                } label: {
                    Text("Open")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let cmd = item.command {
                    Button {
                        onInsertCommand(cmd)
                    } label: {
                        Text(cmd)
                            .font(.caption.monospaced().weight(.semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(.systemBackground))
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await session.fetchAI(workspaceID: workspace.id)
            inventory = loaded
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
