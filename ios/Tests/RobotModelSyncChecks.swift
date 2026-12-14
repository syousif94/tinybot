import Foundation

@main
struct RobotModelSyncChecks {
    static func main() throws {
        let document = RobotRigDocument(assetHash: String(repeating: "a", count: 64))
        let base = try RobotModelRevision.make(document: document, parent: nil, name: "Model", author: "A")
        try base.validate()
        let repeated = try RobotModelRevision.make(document: document, parent: nil, name: "Other", author: "B")
        precondition(base.id == repeated.id)
        var left = document
        left.groups = [RobotRigGroup(name: "Left", parts: [])]
        var right = document
        right.groups = [RobotRigGroup(name: "Right", parts: [])]
        let first = try RobotModelRevision.make(document: left, parent: base, name: "Model", author: "A")
        let second = try RobotModelRevision.make(document: right, parent: base, name: "Model", author: "B")
        let heads = RobotModelRevision.heads([base, first, second])
        precondition(Set(heads.map(\.id)) == Set([first.id, second.id]))
        precondition(RobotModelRevision.heads([base, first]).map(\.id) == [first.id])
        let unchanged = try RobotModelRevision.make(document: left, parent: first, name: "Model", author: "A")
        precondition(unchanged.id == first.id)
        let undo = try RobotModelRevision.make(document: document, parent: first, name: "Model", author: "A")
        precondition(undo.id != base.id)
        precondition(Set(RobotModelRevision.heads([base, first, second, undo]).map(\.id)) == Set([second.id, undo.id]))
        var ordered = document
        ordered.collisionExcludedPartIDs = ["b", "a"]
        var reordered = document
        reordered.collisionExcludedPartIDs = ["a", "b"]
        let canonical = try RobotModelRevision.canonicalDocument(ordered)
        let reorderedCanonical = try RobotModelRevision.canonicalDocument(reordered)
        precondition(canonical == reorderedCanonical)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = RobotModelLibrary(root: root)
        let asset = Data(repeating: 1, count: 20)
        let hash = RobotModelRevision.digest(asset)
        try library.installAsset(asset, hash: hash)
        let stored = RobotRigDocument(assetHash: hash)
        let initial = try library.commit(stored, parent: nil, name: "Model", author: "A")
        var changed = stored
        changed.groups = left.groups
        let child = try library.commit(changed, parent: initial, name: "Model", author: "A")
        changed.groups = right.groups
        let sibling = try library.commit(changed, parent: initial, name: "Model", author: "B")
        let inserted = try library.insert(child)
        precondition(!inserted)
        try library.migrate()
        try library.migrate()
        let persisted = try RobotModelLibrary(root: root).revisions()
        precondition(persisted.count == 3)
        precondition(Set(RobotModelRevision.heads(persisted).map(\.id)) == Set([child.id, sibling.id]))
        let emptyLibrary = RobotModelLibrary(root: root.appendingPathComponent("empty"))
        try emptyLibrary.installAsset(asset, hash: hash)
        do { try emptyLibrary.insert(child); fatalError("Missing ancestor accepted") }
        catch is RobotRigError {}
        print("PASS: migration identity, concurrent versions, fast-forward, no-op saves, undo ancestry, canonical sets")
        print("PASS: atomic persistence, retry deduplication, stale saves, idempotent migration, missing ancestry rejection")
    }
}