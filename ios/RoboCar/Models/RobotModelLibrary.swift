import Foundation

extension Notification.Name {
    static let robotModelLibraryChanged = Notification.Name("robotModelLibraryChanged")
}

final class RobotModelLibrary {
    /// Local-only: renames and deletions are not synced to peers.
    private struct Metadata: Codable {
        var names: [String: String] = [:]
        var deleted: Set<String> = []
        var deletedRevisions: Set<String>? = nil
    }

    let root: URL
    private let lock = NSRecursiveLock()
    private var revisionRoot: URL { root.appendingPathComponent("revisions", isDirectory: true) }
    private var metadataURL: URL { root.appendingPathComponent("library.json") }

    init(root: URL) { self.root = root }

    private func metadata() throws -> Metadata {
        guard FileManager.default.fileExists(atPath: metadataURL.path) else { return Metadata() }
        let data = try Data(contentsOf: metadataURL)
        guard data.count <= 8 * 1024 * 1024 else { throw RobotRigError.invalid("Oversized model library metadata") }
        return try JSONDecoder().decode(Metadata.self, from: data)
    }

    private func updateMetadata(_ body: (inout Metadata) -> Void) throws {
        var value = try metadata()
        body(&value)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: metadataURL, options: .atomic)
    }

    func displayName(_ revision: RobotModelRevision) -> String {
        lock.lock()
        defer { lock.unlock() }
        return (try? metadata().names[revision.documentID]) ?? revision.name
    }

    func isDeleted(_ documentID: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return try metadata().deleted.contains(documentID)
    }

    func isRevisionDeleted(_ id: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return try metadata().deletedRevisions?.contains(id) == true
    }

    func rename(documentID: String, to name: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        guard RobotModelRevision.validID(documentID), !trimmed.isEmpty else { throw RobotRigError.invalid("Invalid model name") }
        try updateMetadata { $0.names[documentID] = trimmed }
        NotificationCenter.default.post(name: .robotModelLibraryChanged, object: nil)
    }

    /// Removes the branch ending at `head`. Revisions shared with other heads of the same document are kept;
    /// the whole document is tombstoned only when no other head remains.
    func delete(head: RobotModelRevision) throws {
        lock.lock()
        defer { lock.unlock() }
        let all = try revisions()
        let siblings = all.filter { $0.documentID == head.documentID }
        let otherHeads = RobotModelRevision.heads(siblings).filter { $0.id != head.id }
        guard !otherHeads.isEmpty else { return try delete(documentID: head.documentID) }
        let byID = Dictionary(siblings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var kept = Set<String>()
        for other in otherHeads {
            var current: RobotModelRevision? = other
            while let revision = current, kept.insert(revision.id).inserted {
                current = revision.parents.first.flatMap { byID[$0] }
            }
        }
        let removed = siblings.filter { !kept.contains($0.id) }
        try updateMetadata { $0.deletedRevisions = ($0.deletedRevisions ?? []).union(removed.map(\.id)) }
        try removeFiles(of: removed, keepingAssetsOf: all.filter { revision in !removed.contains { $0.id == revision.id } })
        NotificationCenter.default.post(name: .robotModelLibraryChanged, object: nil)
    }

    private func removeFiles(of removed: [RobotModelRevision], keepingAssetsOf remaining: [RobotModelRevision]) throws {
        for revision in removed {
            try? FileManager.default.removeItem(at: revisionRoot.appendingPathComponent(revision.id + ".json"))
        }
        for hash in Set(removed.map(\.document.assetHash)).subtracting(remaining.map(\.document.assetHash)) {
            try? FileManager.default.removeItem(at: try assetURL(hash).deletingLastPathComponent())
        }
    }

    /// Removes every revision of the document and tombstones it so sync does not restore it.
    func delete(documentID: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard RobotModelRevision.validID(documentID) else { throw RobotRigError.invalid("Invalid model") }
        try updateMetadata {
            $0.deleted.insert(documentID)
            $0.names[documentID] = nil
        }
        let all = try revisions()
        try removeFiles(of: all.filter { $0.documentID == documentID }, keepingAssetsOf: all.filter { $0.documentID != documentID })
        NotificationCenter.default.post(name: .robotModelLibraryChanged, object: nil)
    }

    func revisions() throws -> [RobotModelRevision] {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: revisionRoot.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: revisionRoot, includingPropertiesForKeys: nil)
        guard files.count <= 20000 else { throw RobotRigError.invalid("Model library revision limit reached") }
        return try files.filter { $0.pathExtension == "json" }.map { url in
            let data = try Data(contentsOf: url)
            guard data.count <= 8 * 1024 * 1024 else { throw RobotRigError.invalid("Oversized model revision") }
            let revision = try JSONDecoder().decode(RobotModelRevision.self, from: data)
            try revision.validate()
            return revision
        }
    }

    func assetURL(_ hash: String) throws -> URL {
        guard RobotModelRevision.validID(hash) else { throw RobotRigError.invalid("Invalid model asset hash") }
        return root.appendingPathComponent(hash, isDirectory: true).appendingPathComponent("model.glb")
    }

    func containsAsset(_ hash: String) throws -> Bool {
        FileManager.default.fileExists(atPath: try assetURL(hash).path)
    }

    func installAsset(_ data: Data, hash: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard data.count >= 20, data.count <= 100 * 1024 * 1024,
              RobotModelRevision.digest(data) == hash else { throw RobotRigError.invalid("Model asset checksum mismatch") }
        let target = try assetURL(hash)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
    }

    /// Deleted documents are skipped unless `restoring` (explicit local import/commit).
    @discardableResult
    func insert(_ revision: RobotModelRevision, restoring: Bool = false) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        try revision.validate()
        if try isDeleted(revision.documentID) {
            guard restoring else { return false }
            try updateMetadata { $0.deleted.remove(revision.documentID) }
        }
        if try isRevisionDeleted(revision.id) {
            guard restoring else { return false }
            try updateMetadata { $0.deletedRevisions?.remove(revision.id) }
        }
        guard try containsAsset(revision.document.assetHash) else { throw RobotRigError.invalid("Missing model asset") }
        let existing = try revisions()
        if existing.contains(where: { $0.id == revision.id }) { return false }
        guard existing.count < 20000,
              revision.parents.allSatisfy({ parent in existing.contains { $0.id == parent && $0.documentID == revision.documentID } }) else {
            throw RobotRigError.invalid("Missing model revision ancestry")
        }
        let data = try JSONEncoder().encode(revision)
        guard data.count <= 8 * 1024 * 1024 else { throw RobotRigError.invalid("Oversized model revision") }
        try FileManager.default.createDirectory(at: revisionRoot, withIntermediateDirectories: true)
        try data.write(to: revisionRoot.appendingPathComponent(revision.id + ".json"), options: .atomic)
        NotificationCenter.default.post(name: .robotModelLibraryChanged, object: nil)
        return true
    }

    func migrate() throws {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for directory in directories where RobotModelRevision.validID(directory.lastPathComponent) {
            let hash = directory.lastPathComponent
            let identity = RobotModelRevision.digest(Data(("legacy:" + hash).utf8))
            if try isDeleted(identity) || revisions().contains(where: { $0.documentID == identity }) { continue }
            guard try containsAsset(hash) else { continue }
            let state = directory.appendingPathComponent("rig.json")
            guard FileManager.default.fileExists(atPath: state.path) else { continue }
            let document = try JSONDecoder().decode(RobotRigDocument.self, from: Data(contentsOf: state))
            guard document.assetHash == hash else { throw RobotRigError.invalid("Rig does not match model") }
            let revision = try RobotModelRevision.make(document: document, parent: nil, name: "Model \(hash.prefix(8))", author: "Imported")
            try insert(revision)
        }
    }

    func commit(_ document: RobotRigDocument, parent: RobotModelRevision?, name: String, author: String) throws -> RobotModelRevision {
        lock.lock()
        defer { lock.unlock() }
        let revision = try RobotModelRevision.make(document: document, parent: parent, name: name, author: author)
        try insert(revision, restoring: true)
        return revision
    }

    /// Copies a model's current rig into a new, independent library entry sharing the same GLB asset.
    @discardableResult
    func duplicate(_ head: RobotModelRevision, author: String) throws -> RobotModelRevision {
        lock.lock()
        defer { lock.unlock() }
        let documentID = RobotModelRevision.digest(Data(("copy:" + UUID().uuidString).utf8))
        let revision = try RobotModelRevision.make(document: head.document, parent: nil, name: displayName(head) + " Copy",
                                                   author: author, documentID: documentID)
        try insert(revision, restoring: true)
        return revision
    }
}