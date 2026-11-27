import Foundation

@main
struct CheckCampusMap {
    static func main() throws {
        let path = CommandLine.arguments.dropFirst().first ?? "UPCPocket/Resources/campus_map.json"
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let atlas = try JSONDecoder().decode(CampusMapAtlas.self, from: data)
        let tdw = try require(atlas.campuses.first { $0.id == "tdw" })
        let gzk = try require(atlas.campuses.first { $0.id == "gzk" })
        precondition(atlas.version == 1 && tdw.network.nodes.count == 1587 && gzk.network.nodes.count == 43)
        precondition(atlas.search("南堂２０１").first?.place.id == "south")
        precondition(atlas.search("唐岛湾校区行政楼").first?.campusID == "tdw")
        precondition(Set(atlas.search("北门").filter { $0.rank == 0 }.map(\.campusID)) == ["gzk", "tdw"])
        let start = try require(tdw.places.first { $0.id == "south-gate" })
        let tennis = try require(tdw.places.first { $0.id == "stadium-tennis" })
        let router = try CampusMapRouter(site: tdw)
        let point = try require(start.point)
        let walk = try router.plan(from: point, originPlace: start, to: tennis, mode: .walk)
        let bike = try router.plan(from: point, originPlace: start, to: tennis, mode: .bike)
        precondition(walk.meters > 500 && walk.legs.allSatisfy { $0.mode == .walk })
        precondition(bike.legs.contains { $0.mode == .bike } && bike.walkingMeters > 5 && bike.seconds < walk.seconds)
        precondition(bike.endpoint.contains("网球场"))
        let roadEnd = try require(bike.legs.last?.to)
        let progress = try require(bike.progress(at: roadEnd, previousRemaining: 0))
        precondition(progress.remaining < 1 && progress.distanceFromRoad < 1)
        let firstWalk = try require(bike.legs.firstIndex { $0.mode == .walk })
        precondition(bike.legs[firstWalk...].allSatisfy { $0.mode == .walk })
        let eastGate = try require(gzk.places.first { $0.name == "南门" && $0.region == "东区" })
        let eastTeaching = try require(gzk.places.first { $0.id == "teach" })
        let eastStart = try require(eastGate.point)
        let eastRouter = try CampusMapRouter(site: gzk)
        let east = try eastRouter.plan(from: eastStart, originPlace: eastGate, to: eastTeaching, mode: .walk)
        precondition(east.meters > 10)
        let west = try require(gzk.places.first { $0.region == "西区" })
        do {
            _ = try eastRouter.plan(from: eastStart, originPlace: eastGate, to: west, mode: .walk)
            preconditionFailure("Disconnected campuses must not have a route.")
        } catch let failure as CampusMapError {
            precondition([CampusMapError.noEnd, .outside, .disconnected].contains(failure))
        }
        print("Campus map checks passed. South gate to tennis: \(Int(bike.meters - bike.walkingMeters)) m cycling + \(Int(bike.walkingMeters)) m walking.")
    }

    private static func require<T>(_ value: T?, line: UInt = #line) throws -> T {
        guard let value else { fatalError("Missing map fixture at line \(line)") }
        return value
    }
}
