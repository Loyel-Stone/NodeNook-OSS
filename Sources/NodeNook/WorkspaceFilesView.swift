import AppKit
import NodeNookCore
import SwiftUI

struct WorkspaceFilesView: View {
    let store: NodeStore
    let server: NodeConfiguration
    @ViewState private var directory: WorkspaceRemoteDirectory?
    @ViewState private var path = ""
    @ViewState private var selection: String?
    @ViewState private var work: Task<Void, Never>?
    @ViewState private var nameEntry: NameEntry?
    @ViewState private var pending: Confirmation?
    @ViewState private var feedback: String?
    @ViewState private var issue: String?

    private struct NameEntry: Identifiable {
        let id = UUID()
        let original: WorkspaceRemoteFile?
    }

    private struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let name: String
        let action: WorkspaceFileAction
    }

    private var entry: WorkspaceRemoteFile? { directory?.files.first { $0.name == selection } }
    private var busy: Bool { work != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Button(L10n.text("上一级"), systemImage: "arrow.up") {
                    if let directory { run(.browse(WorkspaceRemotePath.parent(of: directory.path))) }
                }.labelStyle(.iconOnly).disabled(directory?.path == nil || directory?.path == "/")
                TextField(L10n.text("远端目录（留空为主目录）"), text: $path)
                    .font(.system(.callout, design: .monospaced)).onSubmit { run(.browse(path)) }
                    .accessibilityIdentifier("workspace.sftp.path")
                Button(L10n.text("浏览")) { run(.browse(path)) }.accessibilityIdentifier("workspace.sftp.browse")
            }.disabled(busy || store.evidenceLabel != nil)
            HStack {
                Button(L10n.text("新建目录…"), systemImage: "folder.badge.plus") { nameEntry = NameEntry(original: nil) }
                Button(L10n.text("上传…"), systemImage: "arrow.up") { pickUpload() }
                Spacer(minLength: 6)
                if let entry {
                    if entry.kind == .directory {
                        Button(L10n.text("打开")) {
                            if let target = try? fullPath(entry.name) { run(.browse(target)) }
                        }
                    } else if entry.kind == .file {
                        Button(L10n.text("下载…"), systemImage: "arrow.down") { pickDownload(entry) }
                    }
                    Menu {
                        Button(L10n.text("重命名…")) { nameEntry = NameEntry(original: entry) }
                        Button(L10n.text("删除…"), role: .destructive) { askToDelete(entry) }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel(L10n.text("更多操作"))
                }
            }.disabled(busy || directory == nil || store.evidenceLabel != nil)
            if let directory {
                if directory.files.isEmpty {
                    Text(L10n.text("此目录为空。")).foregroundStyle(.secondary).padding(.vertical, 16)
                } else {
                    Table(directory.files, selection: $selection) {
                        TableColumn(L10n.text("名称")) { file in
                            Label(file.name, systemImage: file.kind == .directory ? "folder" : (file.kind == .file ? "doc" : "link"))
                                .lineLimit(1).truncationMode(.middle).help(file.name)
                        }
                        TableColumn(L10n.text("大小")) { file in
                            Text(file.kind == .file ? file.bytes.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) } ?? "—" : "—")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }.width(min: 76, ideal: 90)
                        TableColumn(L10n.text("权限")) { file in
                            Text(file.permissions.map { String($0, radix: 8) } ?? "—").monospacedDigit().foregroundStyle(.secondary)
                        }.width(min: 92, ideal: 100, max: 116)
                    }.frame(height: 296).disabled(busy).accessibilityIdentifier("workspace.sftp.files")
                }
            } else {
                Text(L10n.text("浏览远端目录后即可传输和整理文件。")).foregroundStyle(.secondary).padding(.vertical, 16)
            }
            if busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(L10n.text("正在处理远端文件…")) }
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let feedback { Text(feedback).font(.callout).foregroundStyle(.secondary) }
            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .onAppear {
            #if DEBUG
            if store.evidenceLabel != nil, directory == nil {
                directory = .example
                path = WorkspaceRemoteDirectory.example.path
            }
            #endif
        }
        .onDisappear { work?.cancel() }
        .sheet(item: $nameEntry) { item in
            WorkspaceFileNameSheet(original: item.original?.name) { name in
                let destination = try fullPath(name)
                if let original = item.original {
                    if original.name != name { run(.rename(source: try fullPath(original.name), destination: destination)) }
                } else {
                    run(.makeDirectory(destination))
                }
            }
        }
        .sheet(item: $pending) { confirmation in
            VStack(alignment: .leading, spacing: 13) {
                Text(L10n.text(confirmation.title)).font(.title3.weight(.semibold))
                Text(server.name).foregroundStyle(.secondary)
                Text(confirmation.name).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Spacer()
                    Button(L10n.text("取消")) { pending = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.text("确认"), role: .destructive) { pending = nil; run(confirmation.action) }
                }
            }.padding(22).frame(width: 450)
        }
    }

    private func askToDelete(_ entry: WorkspaceRemoteFile) {
        do {
            let name = try fullPath(entry.name)
            pending = Confirmation(title: entry.kind == .directory ? "删除远端空目录？" : "删除远端文件？",
                                   name: name, action: .remove(path: name, directory: entry.kind == .directory))
        } catch { issue = error.localizedDescription }
    }

    private func pickUpload() {
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = false
        chooser.allowsMultipleSelection = false
        chooser.resolvesAliases = false
        guard chooser.runModal() == .OK, let url = chooser.url else { return }
        do {
            let target = try fullPath(url.lastPathComponent)
            if let existing = directory?.files.first(where: { $0.name == url.lastPathComponent }) {
                guard existing.kind == .file else { throw WorkspaceFileError.rejected }
                pending = Confirmation(title: "覆盖远端文件？", name: target, action: .upload(source: url, destination: target, overwrite: true))
            } else {
                run(.upload(source: url, destination: target, overwrite: false))
            }
        } catch { issue = error.localizedDescription }
    }

    private func pickDownload(_ file: WorkspaceRemoteFile) {
        let chooser = NSSavePanel()
        chooser.canCreateDirectories = true
        chooser.nameFieldStringValue = file.name
        guard chooser.runModal() == .OK, let url = chooser.url else { return }
        do {
            let target = try fullPath(file.name)
            run(.download(source: target, destination: url, overwrite: FileManager.default.fileExists(atPath: url.path)))
        } catch { issue = error.localizedDescription }
    }

    private func fullPath(_ name: String) throws -> String {
        guard let directory else { throw WorkspaceFileError.missing }
        return try WorkspaceRemotePath.child(name, in: directory.path)
    }

    private func run(_ action: WorkspaceFileAction) {
        guard !busy, store.evidenceLabel == nil else { return }
        issue = nil
        feedback = nil
        work = Task {
            defer { work = nil }
            do {
                let result = try await store.manageWorkspaceFiles(server, action: action, readBackIn: directory?.path)
                try Task.checkCancellation()
                if let result {
                    directory = result
                    path = result.path
                    selection = nil
                    if case .browse = action {} else {
                        feedback = L10n.text("文件操作完成，目录已刷新。")
                    }
                } else if case .download = action {
                    feedback = L10n.text("已下载文件。")
                } else {
                    issue = L10n.text("操作已完成，但目录未能刷新。")
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}

private struct WorkspaceFileNameSheet: View {
    let original: String?
    let save: (String) throws -> Void
    @ViewState private var name = ""
    @ViewState private var issue: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text(original == nil ? "新建目录" : "重命名文件或目录")).font(.title3.weight(.semibold))
            TextField(L10n.text("名称"), text: $name)
            if let issue { Text(issue).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button(L10n.text("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("确认")) {
                    do { try save(name); dismiss() }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(.borderedProminent).disabled(name.isEmpty)
            }
        }.padding(22).frame(width: 380).onAppear { name = original ?? "" }
    }
}
