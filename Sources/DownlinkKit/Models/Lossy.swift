import Foundation

/// An array that drops elements which fail to decode instead of failing the whole document.
/// torlink's JSON (search output, state files) is not a versioned contract, so one odd row
/// must never blank the list.
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var out: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                out.append(element)
            } else {
                _ = try? container.decode(Skip.self)
            }
        }
        elements = out
    }

    private struct Skip: Decodable {}
}

extension KeyedDecodingContainer {
    /// A number of any JSON shape (int or fractional) or nil; never throws on a type mismatch.
    func number(_ key: Key) -> Double? {
        (try? decodeIfPresent(Double.self, forKey: key)) ?? nil
    }

    func int64(_ key: Key) -> Int64? {
        number(key).flatMap { $0.isFinite ? Int64($0) : nil }
    }

    /// File indices: an array of non-negative integers, else nil.
    func indices(_ key: Key) -> [Int]? {
        guard let list = (try? decodeIfPresent([Int].self, forKey: key)) ?? nil, list.allSatisfy({ $0 >= 0 }) else { return nil }
        return list
    }

    func string(_ key: Key) -> String? {
        (try? decodeIfPresent(String.self, forKey: key)) ?? nil
    }
}
