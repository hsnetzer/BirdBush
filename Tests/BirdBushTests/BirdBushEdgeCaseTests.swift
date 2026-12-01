//
//  BirdBushEdgeCaseTests.swift
//
//  Edge-case and brute-force-equivalence tests. The brute-force oracles in
//  this file are deliberately independent linear scans (they share no code
//  with the kd-tree), and all randomness is seeded so failures reproduce.
//

import XCTest
@testable import BirdBush

// MARK: - Seeded RNG (SplitMix64)

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - Points & independent oracles

struct TestPoint {
    let id: Int
    let x: Double
    let y: Double
}

private func makeIndex(_ points: [TestPoint], nodeSize: Int = 64) -> BirdBush<Int> {
    BirdBush<Int>(locations: points, nodeSize: nodeSize,
                  getID: { $0.id }, getX: { $0.x }, getY: { $0.y })
}

private func sqDist(_ p: TestPoint, _ qx: Double, _ qy: Double) -> Double {
    (p.x - qx) * (p.x - qx) + (p.y - qy) * (p.y - qy)
}

/// Independent haversine; the longitude difference is wrapped to [-180, 180]
/// so antimeridian pairs are measured the short way.
private func oracleHav(lon1: Double, lat1: Double, lon2: Double, lat2: Double) -> Double {
    var dLon = (lon1 - lon2).truncatingRemainder(dividingBy: 360)
    if dLon > 180 { dLon -= 360 }
    if dLon < -180 { dLon += 360 }
    let sLat = sin((lat1 - lat2) * .pi / 360)
    let sLon = sin(dLon * .pi / 360)
    return sLat * sLat + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sLon * sLon
}

// MARK: - Edge cases

final class BirdBushEdgeCaseTests: XCTestCase {

    func testEmptyIndexAllQueries() {
        let index = makeIndex([])
        XCTAssertTrue(index.isEmpty)
        XCTAssertEqual(index.count, 0)
        XCTAssertNil(index.nearest(qx: 0, qy: 0))
        XCTAssertEqual(index.range(minX: -1, minY: -1, maxX: 1, maxY: 1), [])
        XCTAssertEqual(index.within(qx: 0, qy: 0, r: 10), [])
        XCTAssertEqual(index.around(lon: 0, lat: 0).count, 0)
        XCTAssertEqual(index.around(lon: 0, lat: 0, maxResults: 5, maxDistance: 1000).count, 0)
    }

    func testSinglePointAllQueries() throws {
        let index = makeIndex([TestPoint(id: 42, x: 3, y: 4)])
        XCTAssertEqual(index.count, 1)
        XCTAssertFalse(index.isEmpty)

        let nearest = try XCTUnwrap(index.nearest(qx: 0, qy: 0))
        XCTAssertEqual(nearest.0, 42)
        XCTAssertEqual(nearest.1, 25) // squared distance

        XCTAssertEqual(index.range(minX: 3, minY: 4, maxX: 3, maxY: 4), [42])
        XCTAssertEqual(index.range(minX: 4, minY: 4, maxX: 9, maxY: 9), [])
        XCTAssertEqual(index.within(qx: 0, qy: 0, r: 5), [42])
        XCTAssertEqual(index.within(qx: 0, qy: 0, r: 4.999), [])

        let around = index.around(lon: 3, lat: 4)
        XCTAssertEqual(around.count, 1)
        XCTAssertEqual(around[0].0, 42)
        XCTAssertEqual(around[0].1, 0) // coincident point: zero haversine
    }

    func testWithinNegativeAndNaNRadiusReturnEmpty() {
        let small = makeIndex([TestPoint(id: 0, x: 0, y: 0),
                               TestPoint(id: 1, x: 1, y: 0),
                               TestPoint(id: 2, x: 10, y: 0)])
        XCTAssertEqual(small.within(qx: 0, qy: 0, r: -2), [])
        XCTAssertEqual(small.within(qx: 0, qy: 0, r: .nan), [])

        // Larger than nodeSize, so the pruning branches are exercised too.
        let points = (0..<200).map { TestPoint(id: $0, x: Double($0 % 20), y: Double($0 / 20)) }
        let big = makeIndex(points, nodeSize: 4)
        XCTAssertEqual(big.within(qx: 10, qy: 5, r: -3), [])
    }

    func testWithinZeroRadiusAndBoundaryInclusivity() {
        let index = makeIndex([TestPoint(id: 0, x: 0, y: 0),
                               TestPoint(id: 1, x: 3, y: 4),   // distance exactly 5
                               TestPoint(id: 2, x: 6, y: 8)],  // distance 10
                              nodeSize: 1)
        XCTAssertEqual(Set(index.within(qx: 0, qy: 0, r: 0)), [0])
        XCTAssertEqual(Set(index.within(qx: 0, qy: 0, r: 5)), [0, 1])
        XCTAssertEqual(Set(index.within(qx: 0, qy: 0, r: 4.999999)), [0])
        XCTAssertEqual(Set(index.within(qx: 0, qy: 0, r: .infinity)), [0, 1, 2])
    }

    func testRangeEdgesInclusiveAndInvertedBoxEmpty() {
        let points = [TestPoint(id: 0, x: 0, y: 0),    // corner
                      TestPoint(id: 1, x: 10, y: 5),   // maxX edge
                      TestPoint(id: 2, x: 5, y: 10),   // maxY edge
                      TestPoint(id: 3, x: 10, y: 10),  // corner
                      TestPoint(id: 4, x: 10.000001, y: 5),
                      TestPoint(id: 5, x: 5, y: -0.000001),
                      TestPoint(id: 6, x: 5, y: 5)]
        let index = makeIndex(points, nodeSize: 2)
        XCTAssertEqual(Set(index.range(minX: 0, minY: 0, maxX: 10, maxY: 10)), [0, 1, 2, 3, 6])
        XCTAssertEqual(index.range(minX: 10, minY: 0, maxX: 0, maxY: 10), []) // minX > maxX
        XCTAssertEqual(index.range(minX: 100, minY: 100, maxX: 200, maxY: 200), [])
        XCTAssertEqual(Set(index.range(minX: -.infinity, minY: -.infinity, maxX: .infinity, maxY: .infinity)),
                       Set(points.map { $0.id }))
    }

    func testNearestTieReturnsAnEquallyNearPoint() throws {
        let index = makeIndex([TestPoint(id: 0, x: 1, y: 0),
                               TestPoint(id: 1, x: -1, y: 0),
                               TestPoint(id: 2, x: 0, y: 5)],
                              nodeSize: 1)
        let nearest = try XCTUnwrap(index.nearest(qx: 0, qy: 0))
        XCTAssertEqual(nearest.1, 1)
        XCTAssertTrue([0, 1].contains(nearest.0))
    }

    func testAroundMaxResultsZeroAndNegativeReturnEmpty() {
        let points = (0..<50).map { TestPoint(id: $0, x: Double($0), y: Double($0 % 7)) }
        let index = makeIndex(points, nodeSize: 4)
        XCTAssertEqual(index.around(lon: 10, lat: 3, maxResults: 0).count, 0)
        XCTAssertEqual(index.around(lon: 10, lat: 3, maxResults: -5).count, 0)
        XCTAssertEqual(index.around(lon: 10, lat: 3, maxResults: 1).count, 1)
        XCTAssertEqual(index.around(lon: 10, lat: 3, maxResults: 10000).count, 50)
    }

    func testAroundMaxDistanceFiltering() {
        // Points every degree along the equator; 1 degree = R * pi/180 meters.
        let points = (0...10).map { TestPoint(id: $0, x: Double($0), y: 0) }
        let index = makeIndex(points, nodeSize: 2)
        let metersPerDegree = 6.371e6 * .pi / 180

        let within2_5 = index.around(lon: 0, lat: 0, maxDistance: 2.5 * metersPerDegree)
        XCTAssertEqual(within2_5.map { $0.0 }, [0, 1, 2])

        XCTAssertEqual(index.around(lon: 0, lat: 0, maxDistance: 0).map { $0.0 }, [0])
        XCTAssertEqual(index.around(lon: 0, lat: 0, maxDistance: -1000).count, 0)
        XCTAssertEqual(index.around(lon: 0, lat: 0, maxDistance: .nan).count, 0)
        XCTAssertEqual(index.around(lon: 0, lat: 0, maxDistance: .infinity).count, points.count)
    }

    func testAroundMaxDistanceBeyondHalfCircumferenceReturnsAll() {
        var rng = SeededRNG(seed: 42)
        let points = (0..<300).map {
            TestPoint(id: $0, x: .random(in: -180...180, using: &rng), y: .random(in: -85...85, using: &rng))
        }
        let index = makeIndex(points, nodeSize: 8)
        // 30,000 km exceeds pi * R (~20,015 km): every point qualifies.
        XCTAssertEqual(index.around(lon: 0, lat: 0, maxResults: 10000, maxDistance: 30_000_000).count, 300)
        XCTAssertEqual(index.around(lon: 0, lat: 0, maxResults: 10000, maxDistance: .pi * 6.371e6).count, 300)
    }

    func testAroundReturnsHaversinesInAscendingOrder() throws {
        let index = makeIndex([TestPoint(id: 0, x: 0, y: 0),
                               TestPoint(id: 1, x: 1, y: 0),
                               TestPoint(id: 2, x: 0, y: 1),
                               TestPoint(id: 3, x: 10, y: 10)])
        let result = index.around(lon: 0, lat: 0)
        XCTAssertEqual(result.first?.0, 0)
        XCTAssertEqual(result.last?.0, 3)
        XCTAssertEqual(Set(result.dropFirst().dropLast().map { $0.0 }), [1, 2]) // exactly tied pair
        for i in 1..<result.count {
            XCTAssertLessThanOrEqual(result[i - 1].1, result[i].1)
        }
        XCTAssertEqual(result[0].1, 0)
        // One degree of arc: central angle pi/180, i.e. ~111,195 m.
        let oneDegree = try XCTUnwrap(result.first { $0.0 == 1 })
        XCTAssertEqual(index.centralAngle(oneDegree.1), .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(BirdBush<Int>.centralAngle(oneDegree.1) * 6.371e6, 111194.9266, accuracy: 0.01)
    }

    func testCentralAngleDomainAndClamping() {
        XCTAssertEqual(BirdBush<Int>.centralAngle(0), 0)
        XCTAssertEqual(BirdBush<Int>.centralAngle(0.5), .pi / 2, accuracy: 1e-15)
        XCTAssertEqual(BirdBush<Int>.centralAngle(1), .pi, accuracy: 1e-15)
        // Rounding can push a computed haversine just outside [0, 1].
        XCTAssertEqual(BirdBush<Int>.centralAngle(1.0000000001), .pi, accuracy: 1e-12)
        XCTAssertEqual(BirdBush<Int>.centralAngle(-0.0000000001), 0, accuracy: 1e-12)
        XCTAssertFalse(BirdBush<Int>.centralAngle(2).isNaN)
        XCTAssertFalse(BirdBush<Int>.centralAngle(-1).isNaN)
    }

    func testAntipodalHaversineNeverProducesNaNAngle() {
        var rng = SeededRNG(seed: 7)
        for _ in 0..<20000 {
            let lon = Double.random(in: -180...180, using: &rng)
            let lat = Double.random(in: -90...90, using: &rng)
            let antipodeLon = lon <= 0 ? lon + 180 : lon - 180
            let hav = BirdBush<Int>.cmpDist(lon1: lon, lat1: lat, lon2: antipodeLon, lat2: -lat)
            XCTAssertFalse(BirdBush<Int>.centralAngle(hav).isNaN)
            XCTAssertEqual(BirdBush<Int>.centralAngle(hav), .pi, accuracy: 1e-6)
        }
    }

    func testDuplicateIDsAreAllReturned() {
        let index = BirdBush<Int>(locations: [(7, 0.0, 0.0), (7, 1.0, 0.0), (8, 2.0, 0.0)],
                                  nodeSize: 1,
                                  getID: { $0.0 }, getX: { $0.1 }, getY: { $0.2 })
        XCTAssertEqual(index.count, 3)
        XCTAssertEqual(index.within(qx: 0, qy: 0, r: 2).filter { $0 == 7 }.count, 2)
        XCTAssertEqual(index.range(minX: -1, minY: -1, maxX: 3, maxY: 1).count, 3)
    }

    // MARK: Codable

    func testCodableRoundTripEmptyAndStringIDs() throws {
        let empty = BirdBush<String>(locations: [String](), getID: { $0 }, getX: { _ in 0 }, getY: { _ in 0 })
        let emptyData = try JSONEncoder().encode(empty)
        let emptyDecoded = try JSONDecoder().decode(BirdBush<String>.self, from: emptyData)
        XCTAssertTrue(emptyDecoded.isEmpty)
        XCTAssertNil(emptyDecoded.nearest(qx: 0, qy: 0))

        var rng = SeededRNG(seed: 11)
        let points = (0..<500).map {
            (id: "p\($0)", x: Double.random(in: -50...50, using: &rng), y: Double.random(in: -50...50, using: &rng))
        }
        let index = BirdBush<String>(locations: points, nodeSize: 4,
                                     getID: { $0.id }, getX: { $0.x }, getY: { $0.y })
        let decoded = try JSONDecoder().decode(BirdBush<String>.self,
                                               from: JSONEncoder().encode(index))
        XCTAssertEqual(decoded.count, index.count)
        XCTAssertEqual(decoded.nodeSize, 4)
        XCTAssertEqual(decoded.nearest(qx: 1, qy: 2)?.0, index.nearest(qx: 1, qy: 2)?.0)
        XCTAssertEqual(Set(decoded.range(minX: -10, minY: -10, maxX: 10, maxY: 10)),
                       Set(index.range(minX: -10, minY: -10, maxX: 10, maxY: 10)))
        XCTAssertEqual(Set(decoded.within(qx: 0, qy: 0, r: 20)), Set(index.within(qx: 0, qy: 0, r: 20)))
        XCTAssertEqual(decoded.around(lon: 1, lat: 2, maxResults: 5).map { $0.0 },
                       index.around(lon: 1, lat: 2, maxResults: 5).map { $0.0 })
    }

    func testCodableDecodesPreviouslyEncodedFormat() throws {
        // Wire format produced by the original synthesized Codable conformance.
        let json = #"{"ids":[10,20],"coords":[0,0,3,4],"nodeSize":64}"#
        let decoded = try JSONDecoder().decode(BirdBush<Int>.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded.nearest(qx: 0, qy: 0)?.0, 10)
        XCTAssertEqual(decoded.within(qx: 0, qy: 0, r: 5).sorted(), [10, 20])
    }

    func testCodableRejectsMalformedPayloads() {
        let payloads = [
            #"{"ids":[1,2],"coords":[0,0],"nodeSize":64}"#,        // coords too short
            #"{"ids":[1],"coords":[0,0,1],"nodeSize":64}"#,        // odd coords count
            #"{"ids":[1,2],"coords":[0,0,1,1],"nodeSize":0}"#,     // nodeSize 0
            #"{"ids":[1,2],"coords":[0,0,1,1],"nodeSize":-3}"#,    // negative nodeSize
        ]
        for json in payloads {
            XCTAssertThrowsError(try JSONDecoder().decode(BirdBush<Int>.self, from: Data(json.utf8)),
                                 "accepted malformed payload: \(json)")
        }
    }
}

// MARK: - Brute-force equivalence

final class BirdBushBruteForceTests: XCTestCase {

    func testFlatQueriesMatchBruteForce() {
        var rng = SeededRNG(seed: 1234)
        for n in [1, 2, 3, 10, 63, 64, 65, 200, 1000, 5000] {
            let points = (0..<n).map {
                TestPoint(id: $0, x: .random(in: -100...100, using: &rng), y: .random(in: -100...100, using: &rng))
            }
            for nodeSize in [1, 2, 10, 64] {
                let index = makeIndex(points, nodeSize: nodeSize)
                for _ in 0..<25 {
                    let qx = Double.random(in: -150...150, using: &rng)
                    let qy = Double.random(in: -150...150, using: &rng)

                    let nearest = index.nearest(qx: qx, qy: qy)
                    let minDist = points.map { sqDist($0, qx, qy) }.min()!
                    XCTAssertEqual(nearest?.1, minDist, "nearest distance n=\(n) nodeSize=\(nodeSize)")
                    XCTAssertEqual(nearest.map { sqDist(points[$0.0], qx, qy) }, minDist,
                                   "nearest id n=\(n) nodeSize=\(nodeSize)")

                    let r = Double.random(in: 0...80, using: &rng)
                    XCTAssertEqual(Set(index.within(qx: qx, qy: qy, r: r)),
                                   Set(points.filter { sqDist($0, qx, qy) <= r * r }.map { $0.id }),
                                   "within n=\(n) nodeSize=\(nodeSize)")

                    let minX = Double.random(in: -120...0, using: &rng)
                    let maxX = minX + .random(in: 0...150, using: &rng)
                    let minY = Double.random(in: -120...0, using: &rng)
                    let maxY = minY + .random(in: 0...150, using: &rng)
                    XCTAssertEqual(Set(index.range(minX: minX, minY: minY, maxX: maxX, maxY: maxY)),
                                   Set(points.filter { $0.x >= minX && $0.x <= maxX && $0.y >= minY && $0.y <= maxY }.map { $0.id }),
                                   "range n=\(n) nodeSize=\(nodeSize)")
                }
            }
        }
    }

    func testAroundMatchesBruteForceIncludingPolesAndAntimeridian() {
        var rng = SeededRNG(seed: 99)
        for trial in 0..<30 {
            let n = [1, 2, 3, 17, 100, 400, 1500][trial % 7]
            let points = (0..<n).map { i -> TestPoint in
                let lon: Double
                let lat: Double
                switch trial % 3 {
                case 0:
                    lon = .random(in: -180...180, using: &rng)
                    lat = .random(in: -90...90, using: &rng)
                case 1: // clustered across the antimeridian
                    lon = Bool.random(using: &rng) ? .random(in: 170...180, using: &rng) : .random(in: -180 ... -170, using: &rng)
                    lat = .random(in: -90...90, using: &rng)
                default: // clustered near the poles
                    lon = .random(in: -180...180, using: &rng)
                    lat = Bool.random(using: &rng) ? .random(in: 80...90, using: &rng) : .random(in: -90 ... -80, using: &rng)
                }
                return TestPoint(id: i, x: lon, y: lat)
            }
            let index = makeIndex(points, nodeSize: [1, 4, 16, 64][trial % 4])
            for _ in 0..<8 {
                let qLon = Double.random(in: -180...180, using: &rng)
                let qLat = Double.random(in: -90...90, using: &rng)
                let k = min(n, 15)
                let got = index.around(lon: qLon, lat: qLat, maxResults: k)
                XCTAssertEqual(got.count, k, "trial \(trial) n=\(n)")

                let oracle = points
                    .map { ($0.id, oracleHav(lon1: qLon, lat1: qLat, lon2: $0.x, lat2: $0.y)) }
                    .sorted { $0.1 < $1.1 }
                let gotHavs = got.map { oracleHav(lon1: qLon, lat1: qLat, lon2: points[$0.0].x, lat2: points[$0.0].y) }

                // Ascending order under the independent oracle.
                for i in 1..<gotHavs.count {
                    XCTAssertLessThanOrEqual(gotHavs[i - 1], gotHavs[i] + 1e-12,
                                             "order trial \(trial) q=(\(qLon),\(qLat))")
                }
                // No point closer than the worst returned point was missed.
                if k > 0, let worst = gotHavs.max() {
                    XCTAssertLessThanOrEqual(worst, oracle[k - 1].1 + 1e-12,
                                             "missed closer point trial \(trial) q=(\(qLon),\(qLat))")
                }
                // Returned haversines agree with the oracle.
                for (entry, hav) in zip(got, gotHavs) {
                    XCTAssertEqual(entry.1, hav, accuracy: 1e-9, "haversine trial \(trial)")
                }
            }
        }
    }

    func testAroundWithMaxDistanceMatchesOracleSet() {
        var rng = SeededRNG(seed: 2024)
        let points = (0..<800).map {
            TestPoint(id: $0, x: .random(in: -180...180, using: &rng), y: .random(in: -85...85, using: &rng))
        }
        let index = makeIndex(points, nodeSize: 16)
        for _ in 0..<20 {
            let qLon = Double.random(in: -180...180, using: &rng)
            let qLat = Double.random(in: -85...85, using: &rng)
            let maxDistance = Double.random(in: 0...5_000_000, using: &rng)
            let got = index.around(lon: qLon, lat: qLat, maxDistance: maxDistance)
            let expected = Set(points.filter {
                BirdBush<Int>.centralAngle(oracleHav(lon1: qLon, lat1: qLat, lon2: $0.x, lat2: $0.y)) * 6.371e6 <= maxDistance
            }.map { $0.id })
            XCTAssertEqual(Set(got.map { $0.0 }), expected, "maxDistance=\(maxDistance)")
            for entry in got {
                XCTAssertLessThanOrEqual(BirdBush<Int>.centralAngle(entry.1) * 6.371e6, maxDistance + 1e-6)
            }
        }
    }

    func testIdenticalPointsAndStructuredInputs() throws {
        // 2000 copies of one point: build must terminate and queries stay exact.
        var points = (0..<2000).map { TestPoint(id: $0, x: 5, y: 5) }
        points.append(TestPoint(id: 9999, x: 6, y: 5))
        let index = makeIndex(points, nodeSize: 16)
        let nearest = try XCTUnwrap(index.nearest(qx: 5, qy: 5))
        XCTAssertEqual(nearest.1, 0)
        XCTAssertTrue(nearest.0 < 2000)
        XCTAssertEqual(index.within(qx: 5, qy: 5, r: 0).count, 2000)
        XCTAssertEqual(index.range(minX: 5, minY: 5, maxX: 5, maxY: 5).count, 2000)
        XCTAssertEqual(index.within(qx: 5, qy: 5, r: 1).count, 2001)

        // Grid (many ties), sorted, and collinear inputs.
        var grid = [TestPoint]()
        for x in 0..<50 { for y in 0..<50 { grid.append(TestPoint(id: x * 50 + y, x: Double(x), y: Double(y))) } }
        let gridIndex = makeIndex(grid, nodeSize: 8)
        XCTAssertEqual(try XCTUnwrap(gridIndex.nearest(qx: 10.4, qy: 20.4)).1, 0.32, accuracy: 1e-12)

        let collinear = (0..<1000).map { TestPoint(id: $0, x: Double($0), y: 7) }
        let lineIndex = makeIndex(collinear, nodeSize: 4)
        XCTAssertEqual(try XCTUnwrap(lineIndex.nearest(qx: 123.4, qy: 9)).0, 123)
        XCTAssertEqual(Set(lineIndex.range(minX: 10, minY: 7, maxX: 12, maxY: 7)), [10, 11, 12])

        let sortedPoints = (0..<1000).map { TestPoint(id: $0, x: Double($0), y: Double(1000 - $0)) }
        let sortedIndex = makeIndex(sortedPoints, nodeSize: 4)
        XCTAssertEqual(try XCTUnwrap(sortedIndex.nearest(qx: 500, qy: 500)).0, 500)
    }
}
