//
//  BirdBush.swift
//
//  Created by Harry Netzer on 12/11/18.
//
//
//  ISC License
//
//  Copyright (c) 2018, Vladimir Agafonkin
//
//  Permission to use, copy, modify, and/or distribute this software for any purpose
//  with or without fee is hereby granted, provided that the above copyright notice
//  and this permission notice appear in all copies.
//
//  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH
//  REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND
//  FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT,
//  INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
//  OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER
//  TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
//  THIS SOFTWARE.
//

import Numerics

public final class BirdBush<U> {
    private(set) var ids = [U]()
    private(set) var coords = [Double]()
    public let nodeSize: Int

    /// The number of points in the index.
    public var count: Int { ids.count }

    /// Whether the index contains no points.
    public var isEmpty: Bool { ids.isEmpty }

    // Designated initializer for already kd-sorted storage (used by `Codable` decoding).
    init(ids: [U], coords: [Double], nodeSize: Int) {
        self.ids = ids
        self.coords = coords
        self.nodeSize = nodeSize
    }

    /// Builds a k-d tree from a `Sequence`. The data split into a pair of arrays, one of the `Double`
    /// coordinates and one of the `U` IDs. Sorting is done using the Floyd-Rivest selection algorithm.
    ///
    /// Birdbush is codable when `U` is.
    ///
    /// - Parameter locations: The points to build the k-d tree.
    /// - Parameter nodeSize: The number of elements at which the k-d tree will cease indexing.
    ///   Must be at least 1.
    /// - Parameter getID: A function to get the id from a point.
    /// - Parameter getX: A function to get the x coordinate from a point. Must be finite.
    /// - Parameter getY: A function to get the y coordinate from a point. Must be finite.
    public init<S: Sequence>(locations: S, nodeSize: Int = 64, getID: (S.Element) -> U, getX: (S.Element) -> Double, getY: (S.Element) -> Double) {
        precondition(nodeSize >= 1, "BirdBush nodeSize must be at least 1 (got \(nodeSize))")
        for location in locations {
            let x = getX(location)
            let y = getY(location)
            precondition(x.isFinite && y.isFinite,
                         "BirdBush coordinates must be finite (got x: \(x), y: \(y)); NaN/infinite coordinates corrupt the kd partition")
            ids.append(getID(location))
            coords.append(x)
            coords.append(y)
        }
        self.nodeSize = nodeSize
        sortKD(left: 0, right: ids.count - 1, axis: 0)
    }

    private func sortKD(left: Int, right: Int, axis: Int) {
        if right - left <= nodeSize { return }

        let mid = left + (right - left) / 2 // middle index

        // sort ids and coords around the middle index so that the halves lie
        // either left/right or top/bottom correspondingly (taking turns)
        select(k: mid, left: left, right: right, axis: axis)

        // recursively kd-sort first half and second half on the opposite axis
        sortKD(left: left, right: mid - 1, axis: 1 - axis)
        sortKD(left: mid + 1, right: right, axis: 1 - axis)
    }

    // custom Floyd-Rivest selection algorithm: sort ids and coords so that
    // [left..k-1] items are smaller than k-th item (on either x or y axis)
    private func select(k: Int, left: Int, right: Int, axis: Int) {
        var right = right
        var left = left

        while right > left {
            if right - left > 600 {
                let doublek = Double(k)
                let n = Double(right - left + 1)
                let m = Double(k - left + 1)
                let z = Double.log(n)
                let s = 0.5 * .exp(2 * z / 3)
                let sd = 0.5 * .sqrt(z * s * (n - s) / n) * (m - n / 2 < 0 ? -1 : 1)
                let newLeft = max(left, Int((doublek - m * s / n + sd).rounded(.down)))
                let newRight = min(right, Int((doublek + (n - m) * s / n + sd).rounded(.down)))
                select(k: k, left: newLeft, right: newRight, axis: axis)
            }

            let t = coords[2 * k + axis]
            var i = left
            var j = right

            swapItem(left, k)
            if coords[2 * right + axis] > t {
                swapItem(left, right)
            }

            while i < j {
                swapItem(i, j)
                i += 1
                j -= 1
                while coords[2 * i + axis] < t { i += 1 }
                while coords[2 * j + axis] > t { j -= 1 }
            }

            if coords[2 * left + axis] == t {
                swapItem(left, j)
            } else {
                j += 1
                swapItem(j, right)
            }

            if j <= k { left = j + 1 }
            if k <= j { right = j - 1 }
        }
    }

    // Used to find NN, within
    static func sqDist(_ firstX: Double, _ firstY: Double, _ secondX: Double, _ secondY: Double) -> Double {
        let diffX = firstX - secondX
        let diffY = firstY - secondY
        return diffX * diffX + diffY * diffY
    }

    private func swapItem(_ i: Int, _ j: Int) {
        ids.swapAt(i, j)
        coords.swapAt(2 * i, 2 * j)
        coords.swapAt(2 * i + 1, 2 * j + 1)
    }
}

// `ids` and `coords` are only mutated while building the index in `init`;
// afterwards a BirdBush is effectively immutable, so it is safe to share
// across tasks when its IDs are.
extension BirdBush: @unchecked Sendable where U: Sendable { }

extension BirdBush: Codable where U: Codable {
    private enum CodingKeys: String, CodingKey {
        case ids, coords, nodeSize
    }

    public convenience init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let ids = try container.decode([U].self, forKey: .ids)
        let coords = try container.decode([Double].self, forKey: .coords)
        let nodeSize = try container.decode(Int.self, forKey: .nodeSize)
        guard coords.count == 2 * ids.count else {
            throw DecodingError.dataCorruptedError(
                forKey: .coords, in: container,
                debugDescription: "coords.count (\(coords.count)) must be 2 * ids.count (\(ids.count))")
        }
        guard nodeSize >= 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .nodeSize, in: container,
                debugDescription: "nodeSize must be at least 1 (got \(nodeSize))")
        }
        guard coords.allSatisfy({ $0.isFinite }) else {
            throw DecodingError.dataCorruptedError(
                forKey: .coords, in: container,
                debugDescription: "coords must all be finite")
        }
        self.init(ids: ids, coords: coords, nodeSize: nodeSize)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ids, forKey: .ids)
        try container.encode(coords, forKey: .coords)
        try container.encode(nodeSize, forKey: .nodeSize)
    }
}
