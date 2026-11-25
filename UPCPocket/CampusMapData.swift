import Foundation

// The bundled v2.1.0 dataset stores WGS84 coordinates as [longitude, latitude].
struct CampusCoordinate: Decodable, Hashable {
    let lon: Double
    let lat: Double

    init(_ lon: Double, _ lat: Double) { self.lon = lon; self.lat = lat }

    init(from decoder: Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        self.init(try pair.decode(Double.self), try pair.decode(Double.self))
        guard lon.isFinite, lat.isFinite, abs(lon) <= 180, abs(lat) <= 90 else {
            throw CampusMapError.invalidData
        }
    }

    func distance(to other: Self) -> Double {
        hypot((other.lon - lon) * cos((lat + other.lat) * .pi / 360), other.lat - lat) * 111_195
    }

    func bearing(to other: Self) -> Double {
        atan2((other.lon - lon) * cos((lat + other.lat) * .pi / 360), other.lat - lat) * 180 / .pi
    }

    func projected(on a: Self, _ b: Self) -> Self {
        let scale = cos((a.lat + b.lat) * .pi / 360)
        let x = (b.lon - a.lon) * scale, y = b.lat - a.lat
        let length = x * x + y * y
        guard length > 0 else { return a }
        let fraction = max(0, min(1, ((lon - a.lon) * scale * x + (lat - a.lat) * y) / length))
        return .init(a.lon + fraction * (b.lon - a.lon), a.lat + fraction * y)
    }
}

enum CampusMapError: String, LocalizedError {
    case invalidData = "校园地图数据无法读取。"
    case outside = "所选位置超出已录入的校园范围。"
    case noStart = "起点附近缺少适合当前方式的道路。"
    case noEnd = "目的地附近缺少已连接的道路。"
    case disconnected = "校内现有路网未连通这两个位置。"
    case nearby = "起点已经在目的地附近。"
    var errorDescription: String? { rawValue }
}

struct CampusMapPlace: Decodable, Identifiable {
    let id: String
    let name: String
    let aliases: [String]
    let kind: String
    let confidence: String
    let point: CampusCoordinate?
    let accessPoint: CampusCoordinate?
    let region: String?
    let parentId: String?
    var isEntrance: Bool { kind == "entrance" }

    var category: String {
        switch kind {
        case "teaching": return "教学"
        case "gate": return "校门"
        case "sport": return "运动"
        case "residence": return "住宿"
        case "food": return "餐饮"
        case "library": return "图书馆"
        case "medical": return "医疗"
        case "entrance": return "楼门"
        case "service": return "服务"
        default: return "地标"
        }
    }
}

struct CampusMapSite: Decodable, Identifiable {
    struct Shape: Decodable { let kind: String; let points: [CampusCoordinate] }
    struct Network: Decodable {
        struct Node: Decodable { let id: String; let point: CampusCoordinate }
        struct Edge: Decodable { let from: String; let to: String; let walk: Bool; let bike: Bool }
        let nodes: [Node]
        let edges: [Edge]
    }
    let id: String
    let name: String
    let bounds: [Double]
    let geometry: [Shape]
    let places: [CampusMapPlace]
    let areas: [[CampusCoordinate]]
    let network: Network

    private func contains(_ point: CampusCoordinate, polygon: [CampusCoordinate], tolerance: Double) -> Bool {
        guard var previous = polygon.last else { return false }
        var inside = false
        for next in polygon {
            if (previous.lat > point.lat) != (next.lat > point.lat),
               point.lon < (next.lon - previous.lon) * (point.lat - previous.lat) / (next.lat - previous.lat) + previous.lon {
                inside.toggle()
            }
            if point.distance(to: point.projected(on: previous, next)) <= tolerance { return true }
            previous = next
        }
        return inside
    }

    func contains(_ point: CampusCoordinate) -> Bool {
        areas.contains { contains(point, polygon: $0, tolerance: 0.7) }
    }

    func buildingContains(_ point: CampusCoordinate) -> Bool {
        geometry.contains { $0.kind == "building" && contains(point, polygon: $0.points, tolerance: 0.05) }
    }

    struct Target { let access: CampusCoordinate; let door: CampusCoordinate?; let name: String? }

    func targets(for place: CampusMapPlace) -> [Target] {
        let host = places.first { $0.id == place.parentId } ?? place
        let entrances = place.isEntrance ? [place] : places.filter { $0.isEntrance && $0.parentId == host.id }
        let targets: [Target] = entrances.compactMap { entrance in
            guard entrance.confidence == "surveyed", let access = entrance.accessPoint, let door = entrance.point,
                  contains(access), contains(door), id != "tdw" || !buildingContains(door) else { return nil }
            return Target(access: access, door: door, name: entrance.name)
        }
        if !targets.isEmpty || place.isEntrance { return targets }
        guard let point = host.point, ["osm", "verified", "verified-area"].contains(host.confidence) else { return [] }
        return [.init(access: point, door: nil, name: nil)]
    }

    func indoorTargets(at point: CampusCoordinate) -> [Target] {
        guard id == "tdw" else { return [] }
        let buildings = geometry.filter { $0.kind == "building" && contains(point, polygon: $0.points, tolerance: 0.05) }
        guard buildings.count == 1, let footprint = buildings.first else { return [] }
        let hosts = places.filter { place in
            guard place.parentId == nil, let marker = place.point else { return false }
            return contains(marker, polygon: footprint.points, tolerance: 0.05)
        }
        guard hosts.count == 1, let host = hosts.first else { return [] }
        return targets(for: host).filter { $0.door != nil }
    }
}

struct CampusMapAtlas: Decodable {
    let version: Int
    let campuses: [CampusMapSite]

    static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "campus_map", withExtension: "json") else { throw CampusMapError.invalidData }
        let atlas = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard atlas.version == 1, Set(atlas.campuses.map(\.id)) == ["tdw", "gzk"],
              atlas.campuses.allSatisfy({ $0.bounds.count == 4 && $0.bounds[0] < $0.bounds[2] && $0.bounds[1] < $0.bounds[3] }) else {
            throw CampusMapError.invalidData
        }
        return atlas
    }

    struct Hit: Identifiable {
        let campusID: String
        let campusName: String
        let place: CampusMapPlace
        let rank: Int
        var id: String { campusID + "/" + place.id }
    }

    static func normalized(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace && !"·-（）()".contains($0) }
    }

    func search(_ raw: String, campusID: String? = nil) -> [Hit] {
        let query = Self.normalized(raw)
        let namedSites = campuses.filter { query.contains($0.name) }.map(\.id)
        var results: [Hit] = []
        for campus in campuses where campusID == nil || campusID == campus.id {
            if !namedSites.isEmpty && !namedSites.contains(campus.id) { continue }
            let term = query.replacingOccurrences(of: campus.name, with: "").replacingOccurrences(of: "校区", with: "")
            for place in campus.places where !place.isEntrance {
                let keys = ([place.name] + place.aliases).map(Self.normalized).filter { !$0.isEmpty }
                let rank: Int
                if term == keys.first { rank = 0 }
                else if keys.contains(term) { rank = 1 }
                else if keys.contains(where: { key in
                    guard term.hasPrefix(key) else { return false }
                    let suffix = String(term.dropFirst(key.count))
                    return suffix.range(of: #"^[a-z]?[0-9]{2,5}(教室|机房|室)?$"#, options: .regularExpression) != nil
                }) { rank = 2 }
                else if term.count >= 2 && keys.contains(where: { $0.count >= 2 && term.contains($0) }) { rank = 3 }
                else if !term.isEmpty && keys.contains(where: { $0.hasPrefix(term) }) { rank = 4 }
                else if term.isEmpty || (keys + [place.category, place.region ?? ""]).contains(where: { $0.contains(term) }) { rank = 5 }
                else { continue }
                results.append(.init(campusID: campus.id, campusName: campus.name, place: place, rank: rank))
            }
        }
        return results.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            return $0.id < $1.id
        }
    }
}

enum CampusTravelMode: String, CaseIterable {
    case walk = "步行", bike = "骑行"
    var speed: Double { self == .walk ? 1.35 : 3.6 }
}

struct CampusMapRoute {
    struct Leg: Hashable {
        let from: CampusCoordinate
        let to: CampusCoordinate
        let mode: CampusTravelMode
        var length: Double { from.distance(to: to) }
    }
    let legs: [Leg]
    let endpoint: String
    let indoorStart: Bool
    var meters: Double { legs.reduce(0) { $0 + $1.length } }
    var seconds: Double { legs.reduce(0) { $0 + $1.length / $1.mode.speed } }
    var walkingMeters: Double { legs.filter { $0.mode == .walk }.reduce(0) { $0 + $1.length } }

    struct Progress {
        let distanceFromRoad: Double
        let remaining: Double
        let cue: String
        let mode: CampusTravelMode
    }

    func progress(at point: CampusCoordinate, previousRemaining: Double? = nil, heading: Double? = nil) -> Progress? {
        var best: (index: Int, score: Double, distance: Double, remaining: Double)?
        var remaining = meters
        for (i, leg) in legs.enumerated() {
            remaining -= leg.length
            let snap = point.projected(on: leg.from, leg.to)
            let ahead = remaining + snap.distance(to: leg.to)
            let offset = point.distance(to: snap)
            let backward = max(0, ahead - (previousRemaining ?? meters) - 15)
            let bearingError = heading.map { abs((leg.from.bearing(to: leg.to) - $0 + 540).truncatingRemainder(dividingBy: 360) - 180) } ?? 0
            let score = offset + min(30, backward) + min(6, bearingError / 24)
            if best == nil || score < best!.score { best = (i, score, offset, ahead) }
        }
        guard let best else { return nil }
        var cue = "沿路线前行"
        let leg = legs[best.index]
        var toTurn = point.projected(on: leg.from, leg.to).distance(to: leg.to)
        for next in legs.indices.dropFirst(best.index + 1) {
            if toTurn > 65 { break }
            let last = legs[next - 1], current = legs[next]
            let angle = (current.from.bearing(to: current.to) - last.from.bearing(to: last.to) + 540).truncatingRemainder(dividingBy: 360) - 180
            let action: String
            if current.mode != last.mode { action = "下车步行" }
            else if abs(angle) >= 155 { action = "掉头" }
            else if abs(angle) >= 35 { action = angle < 0 ? "左转" : "右转" }
            else if abs(angle) >= 25 { action = angle < 0 ? "向左前方行进" : "向右前方行进" }
            else { toTurn += current.length; continue }
            cue = "约 \(Int(toTurn.rounded())) 米后\(action)"
            break
        }
        return .init(distanceFromRoad: best.distance, remaining: max(0, best.remaining), cue: cue, mode: leg.mode)
    }
}

struct CampusMapRouter {
    private struct StreetKey: Hashable {
        let a: Int
        let b: Int
        init(_ u: Int, _ v: Int) { a = min(u, v); b = max(u, v) }
    }

    private struct Street {
        var walkAB = false
        var walkBA = false
        var bikeAB = false
        var bikeBA = false
        func directions(_ mode: CampusTravelMode) -> (Bool, Bool) {
            mode == .walk ? (walkAB, walkBA) : (bikeAB, bikeBA)
        }
    }
    private struct Snap {
        let street: StreetKey
        let point: CampusCoordinate
        let distance: Double
    }
    private struct Arc { let to: Int; let mode: CampusTravelMode; let seconds: Double }
    private struct Graph {
        var points: [CampusCoordinate]
        var arcs: [[Arc]]
        init(_ initial: [CampusCoordinate]) {
            points = initial
            arcs = Array(repeating: [], count: initial.count)
        }
        mutating func addVertex(_ point: CampusCoordinate) -> Int {
            points.append(point)
            arcs.append([])
            return points.count - 1
        }
        mutating func addArc(_ from: Int, _ to: Int, _ mode: CampusTravelMode) {
            let seconds = points[from].distance(to: points[to]) / mode.speed
            arcs[from].append(.init(to: to, mode: mode, seconds: seconds))
        }
    }
    private struct Visit { let node: Int; let cost: Double }
    private struct Queue {
        var items: [Visit] = []
        mutating func push(_ visit: Visit) {
            items.append(visit)
            var index = items.count - 1
            while index > 0 {
                let parent = (index - 1) / 2
                guard items[index].cost < items[parent].cost else { break }
                items.swapAt(index, parent)
                index = parent
            }
        }
        mutating func pop() -> Visit? {
            guard let first = items.first else { return nil }
            let last = items.removeLast()
            if items.isEmpty { return first }
            items[0] = last
            var index = 0
            while 2 * index + 1 < items.count {
                var child = index * 2 + 1
                if child + 1 < items.count && items[child + 1].cost < items[child].cost { child += 1 }
                guard items[index].cost > items[child].cost else { break }
                items.swapAt(index, child)
                index = child
            }
            return first
        }
    }

    private let site: CampusMapSite
    private let nodes: [CampusCoordinate]
    private let streets: [StreetKey: Street]
    init(site: CampusMapSite) throws {
        self.site = site
        nodes = site.network.nodes.map(\.point)
        var indices: [String: Int] = [:]
        for (index, node) in site.network.nodes.enumerated() {
            guard indices.updateValue(index, forKey: node.id) == nil else { throw CampusMapError.invalidData }
        }
        var result: [StreetKey: Street] = [:]
        for edge in site.network.edges {
            guard let from = indices[edge.from], let to = indices[edge.to] else { throw CampusMapError.invalidData }
            if from == to { continue }
            let key = StreetKey(from, to)
            var street = result[key] ?? Street()
            if from == key.a {
                street.walkAB = street.walkAB || edge.walk
                street.bikeAB = street.bikeAB || edge.bike
            } else {
                street.walkBA = street.walkBA || edge.walk
                street.bikeBA = street.bikeBA || edge.bike
            }
            result[key] = street
        }
        streets = result
    }

    private func snap(_ point: CampusCoordinate, mode: CampusTravelMode, within radius: Double, outdoor: Bool = false) -> Snap? {
        var best: Snap?
        for (key, street) in streets {
            let (forward, backward) = street.directions(mode)
            guard forward || backward else { continue }
            let projection = point.projected(on: nodes[key.a], nodes[key.b])
            let distance = projection.distance(to: point)
            guard distance <= radius, distance < (best?.distance ?? .infinity) else { continue }
            if outdoor && site.id == "tdw" && site.buildingContains(projection) { continue }
            best = .init(street: key, point: projection, distance: distance)
        }
        return best
    }

    func plan(from origin: CampusCoordinate, originPlace: CampusMapPlace?, to destination: CampusMapPlace,
              mode: CampusTravelMode) throws -> CampusMapRoute {
        try routes(from: origin, originPlace: originPlace, to: destination, mode: mode, limit: 1)[0]
    }

    func routes(from origin: CampusCoordinate, originPlace: CampusMapPlace?, to destination: CampusMapPlace,
                mode: CampusTravelMode, limit: Int) throws -> [CampusMapRoute] {
        guard site.contains(origin) else { throw CampusMapError.outside }
        let targets = site.targets(for: destination)
        guard !targets.isEmpty else { throw CampusMapError.noEnd }
        let onCampus = targets.filter { site.contains($0.access) }
        guard !onCampus.isEmpty else { throw CampusMapError.outside }
        var start = snap(origin, mode: mode, within: originPlace == nil ? 50 : 65)
        var indoorStart = false
        if start == nil {
            let exits = originPlace.map(site.targets(for:)) ?? site.indoorTargets(at: origin)
            for exit in exits.sorted(by: { $0.access.distance(to: origin) < $1.access.distance(to: origin) }) where exit.door != nil {
                if let nearby = snap(exit.access, mode: mode, within: mode == .walk ? 1 : 50, outdoor: true) {
                    start = nearby
                    indoorStart = true
                    break
                }
            }
        }
        guard let start else { throw CampusMapError.noStart }

        // Cycling and walking use distinct directed layers. The only switch is bike -> walk.
        let modes: [CampusTravelMode] = mode == .walk ? [.walk] : [.walk, .bike]
        let bikeOffset = nodes.count
        var graph = Graph(mode == .walk ? nodes : nodes + nodes)
        var walkingSplits: [StreetKey: [Int]] = [:]
        var cyclingSplits: [StreetKey: [Int]] = [:]
        func insert(_ snap: Snap, _ layer: CampusTravelMode) -> Int {
            let offset = layer == .walk ? 0 : bikeOffset
            for endpoint in [snap.street.a, snap.street.b] where nodes[endpoint].distance(to: snap.point) < 0.1 {
                return offset + endpoint
            }
            let vertex = graph.addVertex(snap.point)
            if layer == .walk { walkingSplits[snap.street, default: []].append(vertex) }
            else { cyclingSplits[snap.street, default: []].append(vertex) }
            return vertex
        }
        let departure = insert(start, mode)
        if mode == .bike {
            for i in nodes.indices { graph.addArc(i + bikeOffset, i, .walk) }
            if let walking = snap(start.point, mode: .walk, within: 0.1) {
                let walkStart = insert(walking, .walk)
                graph.addArc(departure, walkStart, .walk)
            }
        }
        struct End {
            let vertex: Int
            let title: String
            let accessPenalty: Double
            let fallback: Bool
        }
        var ends: [End] = []
        for target in onCampus {
            let walk = snap(target.access, mode: .walk, within: target.door == nil ? 65 : 1, outdoor: true)
            if let walk {
                let arrival = insert(walk, .walk)
                var finish = arrival
                if let door = target.door {
                    finish = graph.addVertex(door)
                    graph.addArc(arrival, finish, .walk)
                }
                ends.append(.init(vertex: finish, title: target.name ?? "目的地附近的道路", accessPenalty: 0, fallback: false))
            }
            if mode == .bike, let bike = snap(target.access, mode: .bike, within: 65, outdoor: true) {
                let arrival = insert(bike, .bike)
                let last = target.door ?? walk?.point ?? bike.point
                let gap = bike.point.distance(to: last)
                ends.append(.init(vertex: arrival, title: gap < 0.1 ? (target.name ?? "目的地附近的道路") : "附近的骑行道路",
                                  accessPenalty: gap / CampusTravelMode.walk.speed, fallback: gap >= 0.1))
                if let walk, walk.point.distance(to: bike.point) < 0.1 {
                    let handoff = insert(walk, .walk)
                    graph.addArc(arrival, handoff, .walk)
                }
            }
        }
        guard !ends.isEmpty else { throw CampusMapError.noEnd }
        for layer in modes {
            let splits = layer == .walk ? walkingSplits : cyclingSplits
            let offset = layer == .walk ? 0 : bikeOffset
            for (key, street) in streets {
                let (forward, backward) = street.directions(layer)
                guard forward || backward else { continue }
                let middle = (splits[key] ?? []).sorted { nodes[key.a].distance(to: graph.points[$0]) < nodes[key.a].distance(to: graph.points[$1]) }
                let vertices = [key.a + offset] + middle + [key.b + offset]
                for (a, b) in zip(vertices, vertices.dropFirst()) {
                    if forward { graph.addArc(a, b, layer) }
                    if backward { graph.addArc(b, a, layer) }
                }
            }
        }
        func shortest(to destinations: [End], avoiding blocked: CampusMapRoute.Leg?) -> (CampusMapRoute, End)? {
            var cost = Array(repeating: Double.infinity, count: graph.points.count)
            var previous: [Int: (from: Int, mode: CampusTravelMode)] = [:]
            var queue = Queue()
            cost[departure] = 0
            queue.push(.init(node: departure, cost: 0))
            while let visit = queue.pop() {
                guard visit.cost == cost[visit.node] else { continue }
                for arc in graph.arcs[visit.node] {
                    if let blocked, graph.points[visit.node] == blocked.from, graph.points[arc.to] == blocked.to { continue }
                    let total = visit.cost + arc.seconds
                    if total < cost[arc.to] {
                        cost[arc.to] = total
                        previous[arc.to] = (visit.node, arc.mode)
                        queue.push(.init(node: arc.to, cost: total))
                    }
                }
            }
            let reachable = destinations.filter { cost[$0.vertex].isFinite }
            guard let end = reachable.min(by: { a, b in
                if a.fallback != b.fallback { return !a.fallback }
                return cost[a.vertex] + a.accessPenalty < cost[b.vertex] + b.accessPenalty
            }) else { return nil }
            var legs: [CampusMapRoute.Leg] = []
            var vertex = end.vertex
            while let parent = previous[vertex] {
                let leg = CampusMapRoute.Leg(from: graph.points[parent.from], to: graph.points[vertex], mode: parent.mode)
                if leg.length >= 0.05 { legs.append(leg) }
                vertex = parent.from
            }
            return (.init(legs: legs.reversed(), endpoint: end.title, indoorStart: indoorStart), end)
        }
        guard let (primary, end) = shortest(to: ends, avoiding: nil) else { throw CampusMapError.disconnected }
        guard primary.meters >= 5 else { throw CampusMapError.nearby }
        guard limit > 1, mode == .walk || primary.walkingMeters < 1 else { return [primary] }

        // Examine evenly distributed streets, retain distinct legal alternatives to the same entrance.
        let sampleCount = min(24, primary.legs.count)
        var candidates: [CampusMapRoute] = []
        for sample in 0..<sampleCount {
            let leg = primary.legs[sample * primary.legs.count / sampleCount]
            guard let (other, _) = shortest(to: [end], avoiding: leg),
                  other.seconds <= primary.seconds * 1.65 else { continue }
            candidates.append(other)
        }
        var choices = [primary]
        for alternative in candidates.sorted(by: { $0.seconds < $1.seconds }) {
            guard choices.count < min(limit, 3) else { break }
            let proposed = Set(alternative.legs)
            if choices.allSatisfy({ known in
                let common = known.legs.filter { proposed.contains($0) }.reduce(0) { $0 + $1.length }
                return common < min(known.meters, alternative.meters) * 0.90
            }) { choices.append(alternative) }
        }
        return choices
    }
}
