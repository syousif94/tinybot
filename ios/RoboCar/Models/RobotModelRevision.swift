import Foundation
import CryptoKit

struct RobotModelRevision: Codable, Equatable, Identifiable {
    var format = 1
    let id: String
    let documentID: String
    let parents: [String]
    let name: String
    let author: String
    let createdAt: Date
    let document: RobotRigDocument

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func validID(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func canonicalDocument(_ document: RobotRigDocument) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(document)) as! [String: Any]
        if let excluded = object["collisionExcludedPartIDs"] as? [String] {
            object["collisionExcludedPartIDs"] = excluded.sorted()
        }
        if var groups = object["groups"] as? [[String: Any]] {
            for index in groups.indices {
                if let parts = groups[index]["parts"] as? [String] { groups[index]["parts"] = parts.sorted() }
            }
            object["groups"] = groups
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// `documentID` starts a separate model (e.g. a duplicate) instead of the asset's default identity.
    static func make(document: RobotRigDocument, parent: RobotModelRevision?, name: String, author: String, documentID newDocumentID: String? = nil) throws -> Self {
        if let parent, parent.document == document { return parent }
        let documentID = parent?.documentID ?? newDocumentID ?? digest(Data(("legacy:" + document.assetHash).utf8))
        let parents = parent.map { [$0.id] } ?? []
        let payload = try canonicalDocument(document)
        let id = digest(Data((documentID + parents.joined()).utf8) + payload)
        return Self(id: id, documentID: documentID, parents: parents, name: String(name.prefix(128)),
                    author: String(author.prefix(128)), createdAt: parent == nil && newDocumentID == nil ? Date(timeIntervalSince1970: 0) : Date(), document: document)
    }

    func validate() throws {
        guard format == 1, Self.validID(id), Self.validID(documentID), Self.validID(document.assetHash),
              parents.count <= 1, parents.allSatisfy(Self.validID), !parents.contains(id),
              !name.isEmpty, name.utf8.count <= 512, author.utf8.count <= 512,
              (1...2).contains(document.version), document.groups.count <= 2000,
              id == Self.digest(Data((documentID + parents.joined()).utf8) + (try Self.canonicalDocument(document))) else {
            throw RobotRigError.invalid("Invalid model revision")
        }
    }

    static func heads(_ revisions: [Self]) -> [Self] {
        let parents = Set(revisions.flatMap(\.parents))
        return revisions.filter { !parents.contains($0.id) }.sorted { $0.id < $1.id }
    }
}