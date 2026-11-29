import Foundation

/// The filter bar's buttons. Downloading, Sharing, Paused, Finished and Error split the
/// list with no overlap; All and Active cut across them.
public enum TransferFilter: String, CaseIterable, Sendable {
    case all, active, downloading, sharing, paused, finished, error

    public var title: String {
        switch self {
        case .all: "All"
        case .active: "Active"
        case .downloading: "Downloading"
        case .sharing: "Sharing"
        case .paused: "Paused"
        case .finished: "Finished"
        case .error: "Error"
        }
    }

    public func matches(_ row: TransferRow) -> Bool {
        switch self {
        case .all: true
        case .active: row.downSpeed > 0 || row.upSpeed > 0
        case .downloading: [.downloading, .queued, .unknown].contains(row.state)
        case .sharing: row.state == .seeding
        case .paused: row.state == .paused
        case .finished: row.state == .finished
        case .error: row.state == .failed || row.state == .missing
        }
    }

    public static func counts(_ rows: [TransferRow]) -> [TransferFilter: Int] {
        Dictionary(uniqueKeysWithValues: allCases.map { filter in (filter, rows.filter(filter.matches).count) })
    }
}

/// View > Sort Transfers By. Every order keeps ties in queue order, and unknown dates,
/// times and sizes go last whichever way the list is turned.
public enum TransferSort: String, CaseIterable, Sendable {
    case queueOrder, activity, dateAdded, name, progress, timeRemaining, size, state

    public var title: String {
        switch self {
        case .queueOrder: "Queue Order"
        case .activity: "Activity"
        case .dateAdded: "Date Added"
        case .name: "Name"
        case .progress: "Progress"
        case .timeRemaining: "Time Remaining"
        case .size: "Size"
        case .state: "State"
        }
    }

    /// `rows` arrive in queue order.
    public func sorted(_ rows: [TransferRow], reversed: Bool) -> [TransferRow] {
        guard self != .queueOrder else { return reversed ? rows.reversed() : rows }
        return rows.enumerated().sorted { a, b in
            switch compare(a.element, b.element) {
            case .same: a.offset < b.offset
            case .ascending: !reversed
            case .descending: reversed
            case .unknownLast(let aUnknown): !aUnknown
            }
        }.map(\.element)
    }

    private enum Order { case ascending, descending, same, unknownLast(aUnknown: Bool) }

    private func compare(_ a: TransferRow, _ b: TransferRow) -> Order {
        switch self {
        case .queueOrder: .same
        case .activity: Self.order(b.downSpeed + b.upSpeed, a.downSpeed + a.upSpeed)
        case .dateAdded: Self.order(a.addedAt, b.addedAt)
        case .name: Self.order(a.name.localizedStandardCompare(b.name))
        case .progress: Self.order(a.progress, b.progress)
        case .timeRemaining: Self.order(a.eta, b.eta)
        case .size: Self.order(a.totalBytes.flatMap { $0 > 0 ? $0 : nil }, b.totalBytes.flatMap { $0 > 0 ? $0 : nil })
        case .state: Self.order(Self.rank(a.state), Self.rank(b.state))
        }
    }

    private static func order(_ result: ComparisonResult) -> Order {
        switch result {
        case .orderedAscending: .ascending
        case .orderedDescending: .descending
        case .orderedSame: .same
        }
    }

    private static func order<T: Comparable>(_ a: T, _ b: T) -> Order {
        a < b ? .ascending : a > b ? .descending : .same
    }

    private static func order<T: Comparable>(_ a: T?, _ b: T?) -> Order {
        switch (a, b) {
        case let (a?, b?): order(a, b)
        case (nil, nil): .same
        case (nil, _): .unknownLast(aUnknown: true)
        case (_, nil): .unknownLast(aUnknown: false)
        }
    }

    private static func rank(_ state: TransferState) -> Int {
        [.downloading, .queued, .unknown, .seeding, .paused, .failed, .missing, .finished].firstIndex(of: state) ?? 0
    }
}

public enum TransferQuery {
    /// Rows in queue order, narrowed by the filter button and the filter field, then sorted.
    public static func apply(_ rows: [TransferRow], filter: TransferFilter, text: String, sort: TransferSort, reversed: Bool) -> [TransferRow] {
        let words = text.split(whereSeparator: \.isWhitespace)
        let kept = rows.filter { row in
            filter.matches(row) && words.allSatisfy { row.name.range(of: $0, options: .caseInsensitive) != nil }
        }
        return sort.sorted(kept, reversed: reversed)
    }
}
