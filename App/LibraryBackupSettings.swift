import AppKit
import SwiftUI
import TrainerCore
import UniformTypeIdentifiers

struct LibraryBackupSettings: View {
    let library: Library
    let canManage: Bool
    let restored: () -> Void
    @Environment(EngineConnection.self) private var connection
    @State private var selection: BackupFile?
    @State private var notice: String?
    @State private var savedInFolder: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Encrypted library backup", systemImage: "lock.doc")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("To move to another Mac, copy the backup file there and choose Restore backup. Keep the file private.")
                .foregroundStyle(Desk.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Create backup…") { choose(restoring: false) }
                Button("Restore backup…") { choose(restoring: true) }
                    .disabled(connection.blocksRestore)
            }
            .disabled(!canManage || !library.canCompactHistory)
            if connection.workerRemembered || connection.engine.remoteScreening {
                Text("Before restoring, choose Use this Mac under Settings → Analysis → Private worker.")
                    .font(.callout).foregroundStyle(Desk.muted)
            } else if connection.checking {
                Text("Wait for the engine check to finish before restoring.").font(.callout).foregroundStyle(Desk.muted)
            }
            if !canManage || !library.canCompactHistory {
                Text(library.busy ?? "Return to the main screen and wait for the saved library to be idle.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            if let notice { Text(notice).fixedSize(horizontal: false, vertical: true) }
            if let savedInFolder {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([savedInFolder]) }
            }
        }
        .sheet(item: $selection) { file in
            LibraryBackupSheet(library: library, file: file, canManage: canManage) { saved in
                if file.restoring {
                    notice = "Library restored. Reconnect accounts in Settings → Accounts to resume sync."
                    restored()
                } else if let saved, saved != file.url {
                    savedInFolder = saved
                    let folder = saved.deletingLastPathComponent().lastPathComponent
                    notice = "Encrypted backup saved inside the new “\(folder)” folder. Keep the password somewhere safe."
                } else {
                    notice = "Encrypted backup saved. Keep the password somewhere safe."
                }
            }
        }
    }

    private func choose(restoring: Bool) {
        guard canManage, library.canCompactHistory, !restoring || !connection.blocksRestore else { return }
        let panel: NSSavePanel
        if restoring {
            let open = NSOpenPanel()
            open.canChooseDirectories = false
            open.allowsMultipleSelection = false
            open.prompt = "Choose"
            panel = open
        } else {
            panel = NSSavePanel()
            let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
            panel.nameFieldStringValue = "Blunderstudy-\(stamp).blunderstudy"
            panel.message = "Choose a new filename. You’ll set a password before the backup is written."
        }
        panel.allowedContentTypes = [UTType(filenameExtension: "blunderstudy") ?? .data]
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        savedInFolder = nil
        guard url.pathExtension.lowercased() == "blunderstudy",
              restoring || !FileManager.default.fileExists(atPath: url.path) else {
            notice = restoring ? "Choose a .blunderstudy backup." : "Choose a new .blunderstudy filename. Existing files are kept."
            return
        }
        notice = nil
        selection = BackupFile(url: url, restoring: restoring)
    }
}

private extension EngineConnection {
    var blocksRestore: Bool { checking || workerRemembered || engine.remoteScreening }
}

struct BackupFile: Identifiable {
    let id = UUID()
    let url: URL
    let restoring: Bool
}

struct LibraryBackupSheet: View {
    let library: Library
    let file: BackupFile
    let canManage: Bool
    let completed: (URL?) -> Void
    @Environment(EngineConnection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var includeReferenceCollections = true
    @State private var collectionProblem: CollectionBackupError?
    @State private var preview: LibraryBackupPreview?
    @State private var confirming = false
    @State private var task: Task<Void, Never>?
    @State private var stopping = false
    @State private var problem: String?
    @FocusState private var passwordFocused: Bool

    private var passwordIssue: String? {
        if password.utf8.count > 4096 { return "Use at most 4,096 UTF-8 bytes." }
        if password.count < 12 || password.allSatisfy(\.isWhitespace) {
            return "Use at least 12 characters, including a non-space character."
        }
        if !file.restoring && confirmation.isEmpty { return "Enter the password again to confirm." }
        if !file.restoring && password != confirmation { return "The passwords don’t match." }
        return nil
    }

    private var ready: Bool {
        task == nil && canManage && library.canCompactHistory && (!file.restoring || !connection.blocksRestore)
            && (preview != nil || passwordIssue == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(file.restoring ? "Restore backup" : "Create encrypted backup")
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(Desk.muted)
            }
            if let preview { summary(preview) } else { credentials.disabled(task != nil) }
            if let problem { Text(problem).foregroundStyle(Desk.warning).fixedSize(horizontal: false, vertical: true) }
            if let collectionProblem {
                VStack(alignment: .leading, spacing: 8) {
                    Text(collectionProblem.localizedDescription)
                        .foregroundStyle(Desk.warning).fixedSize(horizontal: false, vertical: true)
                    Button("Back up without collections") {
                        includeReferenceCollections = false
                        start()
                    }.disabled(!ready)
                }
            }
            HStack {
                if task != nil {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(stopping ? "Stopping…" : library.busy ?? "Checking backup…").foregroundStyle(Desk.muted)
                }
                Spacer()
                Button("Cancel") {
                    if let task { stopping = true; task.cancel() } else { dismiss() }
                }.keyboardShortcut(.cancelAction).disabled(stopping)
                if preview == nil {
                    Button(file.restoring ? "Preview" : "Create backup") { start() }
                        .keyboardShortcut(.defaultAction).disabled(!ready)
                } else {
                    Button("Replace library…", role: .destructive) { confirming = true }.disabled(!ready)
                }
            }
        }
        .padding(24).frame(width: 490)
        .interactiveDismissDisabled(task != nil)
        .onAppear { passwordFocused = true }
        .onDisappear { task?.cancel(); password = ""; confirmation = ""; preview = nil }
        .alert("Replace the library on this Mac?", isPresented: $confirming) {
            Button("Replace library", role: .destructive) { start(replacing: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces your current games, studies and practice progress with the previewed backup. Existing reference collections stay available. Automatic game sync will be disconnected.")
        }
    }

    private var credentials: some View {
        VStack(alignment: .leading, spacing: 10) {
            if file.restoring {
                Text("Enter the backup password to verify the file and preview its contents. Nothing changes until you confirm.")
            } else {
                Text("Includes games, analysis, studies, reviews, puzzle history and account names. Logins and unfinished CSV imports stay here.")
                Toggle("Include reference collections", isOn: $includeReferenceCollections)
                    .toggleStyle(.checkbox)
                    .onChange(of: includeReferenceCollections) { collectionProblem = nil }
                if !includeReferenceCollections {
                    Text("Add the collections again on the new Mac to replay their games.")
                        .font(.callout).foregroundStyle(Desk.muted)
                }
                Text("Some drives need a new folder for the backup. Cloud folders may sync the file.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            SecureField("Backup password", text: $password).focused($passwordFocused)
            if !file.restoring {
                SecureField("Confirm password", text: $confirmation)
                Text("Save this password separately. Blunderstudy can’t recover it.")
                    .font(.callout).foregroundStyle(Desk.muted)
            }
            if let passwordIssue, !password.isEmpty || !file.restoring {
                Text(passwordIssue).font(.callout).foregroundStyle(Desk.muted)
            }
        }
        .onChange(of: password) { problem = nil }
        .onChange(of: confirmation) { problem = nil }
    }

    private func summary(_ value: LibraryBackupPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Created \(value.created.formatted(date: .abbreviated, time: .shortened))").font(.headline)
            count("Games", value.games)
            count("Studies", value.studies)
            count("Practice attempts", value.attempts)
            count("Scheduled reviews", value.reviews)
            count("Puzzle visits", value.puzzleVisits)
            if value.includesReferenceCollections {
                count("Reference collections", value.collections)
            } else {
                Text("Reference collections were left out. Collections on this Mac will stay in place.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Text("Blunderstudy keeps an unencrypted copy of your current library in a Before-restore folder on this Mac until you remove it.")
                .fixedSize(horizontal: false, vertical: true)
        }.monospacedDigit()
    }

    private func count(_ label: String, _ value: Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value.formatted())
        }
        .accessibilityElement(children: .combine)
    }

    private func start(replacing: Bool = false) {
        // A delayed Return from the password form must never authorize replacement.
        guard ready, replacing == (preview != nil) else { return }
        let approved = preview
        let supplied = password
        let include = includeReferenceCollections
        problem = nil
        collectionProblem = nil
        task = Task {
            defer { task = nil; stopping = false }
            do {
                try Task.checkCancellation()
                guard !file.restoring || !connection.blocksRestore else { return }
                if let approved {
                    try await library.restoreBackup(approved)
                    completed(nil)
                } else if file.restoring {
                    let checked = try await library.previewBackup(from: file.url, password: supplied)
                    try Task.checkCancellation()
                    guard supplied == password else { return }
                    // The verified preview replaces the form. A different file needs a new sheet.
                    password = ""
                    preview = checked
                    return
                } else {
                    let saved = try await library.exportBackup(to: file.url, password: supplied,
                                                               includeReferenceCollections: include)
                    completed(saved)
                }
                dismiss()
            } catch is CancellationError {
                dismiss()
            } catch let error as CollectionBackupError {
                collectionProblem = error
            } catch {
                preview = nil
                problem = (error as? StorageError)?.errorDescription ?? "Couldn’t finish. Check the file and available disk space."
            }
        }
    }
}
