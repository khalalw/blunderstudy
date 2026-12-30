import SwiftUI
import TrainerCore

struct StorageSettings: View {
    let library: Library
    let canManage: Bool
    @State private var usage: StorageUsage?
    @State private var selected = Set<StorageUsage.Backup>()
    @State private var confirmation = [StorageUsage.Backup]()
    @State private var confirmCleanup = false
    @State private var refreshing = true
    @State private var notice: String?

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        LibraryBackupSettings(library: library, canManage: canManage && !refreshing) {
            notice = nil
            Task { await refresh() }
        }
        .settingsTarget(.storage)
        Divider()
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("File sizes").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if refreshing { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(refreshing || library.busy != nil)
            }
            if let usage {
                VStack(spacing: 10) {
                    row("Library", "books.vertical", usage.library)
                    row("Reference files", "doc.on.doc", usage.references)
                    row("Position indexes", "text.magnifyingglass", usage.indexes)
                    row("Endgame tables and tools", "wrench.and.screwdriver", usage.tools)
                    row("Automatic backups", "clock.arrow.circlepath", usage.backupBytes)
                    row("Other", "folder", usage.other)
                    Divider()
                    row("Caches", "internaldrive", usage.caches)
                }
                .padding(16).background(Desk.surface, in: RoundedRectangle(cornerRadius: 10))
            } else if !refreshing {
                Text("Couldn’t read file sizes. Check permissions and refresh.")
            }
            if let notice { Text(notice).fixedSize(horizontal: false, vertical: true) }
        }
        .task { await refresh() }
        Divider()
        VStack(alignment: .leading, spacing: 8) {
            Text("History cleanup").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Remove obsolete history and free unused space. Cleanup keeps current games, studies and reviews. It saves a backup before making changes.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            if !canManage || !library.canCompactHistory {
                Text(library.busy ?? "Return to the main screen and wait for the saved library to be idle.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            Button("Compact history…") { confirmCleanup = true }
                .disabled(!canManage || !library.canCompactHistory || refreshing)
        }
        .alert("Compact library history?", isPresented: $confirmCleanup) {
            Button("Compact history") { Task { await compact() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The library will be unavailable during cleanup. Allow three times its size in free space. The new backup can increase total disk use.")
        }
        Divider()
        if let usage {
            backups(usage.backups)
        }
    }

    private func row(_ title: String, _ icon: String, _ bytes: Int64) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Desk.muted).frame(width: 20).accessibilityHidden(true)
            Text(title)
            Spacer()
            Text(size(bytes)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func backups(_ files: [StorageUsage.Backup]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Automatic backups").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Delete selected…", role: .destructive) {
                    confirmation = files.filter(selected.contains)
                }.disabled(selected.isEmpty || refreshing || !canManage || !library.canCompactHistory)
            }
            Text(files.isEmpty ? "No automatic backups found." : "Keep a verified copy on another drive before deleting backups.")
                .foregroundStyle(Desk.muted)
            ForEach(files) { backup in
                Toggle(isOn: Binding(get: { selected.contains(backup) }, set: { checked in
                    if checked { selected.insert(backup) } else { selected.remove(backup) }
                })) {
                    HStack {
                        Text(backup.title)
                        Spacer()
                        Text(backup.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Desk.muted)
                        Text(size(backup.bytes)).monospacedDigit().frame(minWidth: 80, alignment: .trailing)
                    }
                }
                .toggleStyle(.checkbox)
                .help(backup.id)
            }
        }
        .alert("Permanently delete selected backups?", isPresented: Binding(
            get: { !confirmation.isEmpty }, set: { if !$0 { confirmation = [] } }
        ), presenting: confirmation) { files in
            Button("Delete", role: .destructive) {
                guard canManage, library.canCompactHistory else { return }
                do {
                    try StorageUsage.delete(files)
                    notice = "Deleted the selected backups."
                } catch {
                    notice = "Couldn’t delete all selected backups. Check the refreshed list."
                }
                Task { await refresh() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { files in
            Text("Selected backups (\(files.count)) use \(size(files.reduce(0) { $0 + $1.bytes })). You can’t undo this. Your current library won’t change.")
        }
    }

    private func refresh() async {
        refreshing = true
        defer { refreshing = false }
        selected.removeAll()
        do { usage = try await StorageUsage.scan() }
        catch is CancellationError { return }
        catch { usage = nil }
    }

    private func compact() async {
        guard canManage else { return }
        do {
            let result = try await library.compactHistory()
            notice = result.backup == nil ? "History is already compact." :
                "Library compacted from \(size(Int64(result.before.bytes))) to \(size(Int64(result.after.bytes))). A backup was saved."
        } catch {
            notice = error.localizedDescription
        }
        await refresh()
    }
}
