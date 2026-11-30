import Foundation

/// A result handed out of a main-actor closure that runs later.
@MainActor final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

/// What the file sheet asks about.
public struct FilePick: Identifiable, Sendable {
    public enum Kind: Sendable {
        /// An opened .torrent, not added yet.
        case torrent(Data)
        /// An item already added with Choose Files… (`files: []`), waiting for its choice.
        case added(id: String)
    }

    public let id = UUID()
    public var kind: Kind
    public var name: String
    public var files: [TorrentFile]
    public var destination: URL?

    public init(kind: Kind, name: String, files: [TorrentFile], destination: URL?) {
        (self.kind, self.name, self.files, self.destination) = (kind, name, files, destination)
    }
}
