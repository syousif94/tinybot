import Foundation
import ZIPFoundation

enum RobotModelArchive {
    static let fileExtension = "tb"
    /// Files exported before the rename used .robocar; they have the same contents.
    static func isDocument(_ url: URL) -> Bool { [fileExtension, "robocar"].contains(url.pathExtension.lowercased()) }

    struct Manifest: Codable {
        var format = 1
        let selected: String
        let revisions: [RobotModelRevision]
    }

    static func export(_ selected: RobotModelRevision, library: RobotModelLibrary) throws -> URL {
        let all = Dictionary(uniqueKeysWithValues: try library.revisions().map { ($0.id, $0) })
        var history: [RobotModelRevision] = []
        var current: RobotModelRevision? = selected
        var visited = Set<String>()
        while let revision = current {
            guard visited.insert(revision.id).inserted, history.count < 20000,
                  revision.document.assetHash == selected.document.assetHash else { throw RobotRigError.invalid("Invalid document history") }
            history.append(revision)
            current = revision.parents.first.flatMap { all[$0] }
            if !revision.parents.isEmpty, current == nil { throw RobotRigError.invalid("Incomplete document history") }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RobotExport-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let manifest = try JSONEncoder().encode(Manifest(selected: selected.id, revisions: history.reversed()))
            guard manifest.count <= 32 * 1024 * 1024 else { throw RobotRigError.invalid("Document history exceeds export limit") }
            let manifestURL = directory.appendingPathComponent("manifest.json")
            try manifest.write(to: manifestURL, options: .atomic)
            let name = library.displayName(selected).components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let target = directory.appendingPathComponent(String(name.isEmpty ? "Robot" : name.prefix(60)) + "." + fileExtension)
            let archive = try Archive(url: target, accessMode: .create)
            try archive.addEntry(with: "manifest.json", fileURL: manifestURL, compressionMethod: .deflate)
            try archive.addEntry(with: "model.glb", fileURL: library.assetURL(selected.document.assetHash))
            try FileManager.default.removeItem(at: manifestURL)
            return target
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func importFile(_ url: URL, library: RobotModelLibrary) throws -> RobotModelRevision {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 140 * 1024 * 1024 else {
            throw RobotRigError.invalid("Robot document exceeds size limit")
        }
        let archive = try Archive(url: url, accessMode: .read)
        var entries: [String: Entry] = [:]
        for entry in archive {
            guard ["manifest.json", "model.glb"].contains(entry.path), entry.type == .file,
                  entries[entry.path] == nil else { throw RobotRigError.invalid("Unexpected archive entry") }
            entries[entry.path] = entry
        }
        guard let manifestEntry = entries["manifest.json"], let modelEntry = entries["model.glb"],
              manifestEntry.uncompressedSize <= 32 * 1024 * 1024,
              modelEntry.uncompressedSize >= 20, modelEntry.uncompressedSize <= 100 * 1024 * 1024 else {
            throw RobotRigError.invalid("Invalid robot archive size or contents")
        }
        func extract(_ entry: Entry, limit: Int) throws -> Data {
            var data = Data()
            let checksum = try archive.extract(entry, bufferSize: 64 * 1024) { chunk in
                guard data.count + chunk.count <= limit else { throw RobotRigError.invalid("Archive extraction limit exceeded") }
                data.append(chunk)
            }
            guard checksum == entry.checksum, data.count == entry.uncompressedSize else { throw RobotRigError.invalid("Archive checksum mismatch") }
            return data
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: extract(manifestEntry, limit: 32 * 1024 * 1024))
        guard manifest.format == 1, !manifest.revisions.isEmpty, manifest.revisions.count <= 20000,
              Set(manifest.revisions.map(\.id)).count == manifest.revisions.count,
              let selected = manifest.revisions.last, selected.id == manifest.selected else { throw RobotRigError.invalid("Invalid robot manifest") }
        var previous: String?
        for revision in manifest.revisions {
            try revision.validate()
            guard revision.documentID == selected.documentID, revision.document.assetHash == selected.document.assetHash,
                  revision.parents == previous.map({ [$0] }) ?? [] else { throw RobotRigError.invalid("Invalid archive revision ancestry") }
            previous = revision.id
        }
        let model = try extract(modelEntry, limit: 100 * 1024 * 1024)
        try RobotModelStorage.validateGLB(model)
        try library.installAsset(model, hash: selected.document.assetHash)
        for revision in manifest.revisions { try library.insert(revision, restoring: true) }
        return selected
    }
}