import SwiftUI
import CoreLocation

private final class CampusMapLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var latest: CLLocation?
    @Published private(set) var heading: Double?
    @Published private(set) var message: String?
    private var manager: CLLocationManager?
    private var requested = false
    private var tracking = false

    func request(continuous: Bool) {
        requested = true
        tracking = continuous
        message = "正在获取当前位置…"
        let service = manager ?? CLLocationManager()
        manager = service
        service.delegate = self
        service.desiredAccuracy = kCLLocationAccuracyBest
        service.distanceFilter = 3
        updateAuthorization(service)
    }

    func stop() {
        requested = false
        tracking = false
        manager?.stopUpdatingLocation()
        manager?.stopUpdatingHeading()
        heading = nil
        message = nil
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if requested { updateAuthorization(manager) }
    }

    private func updateAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            if tracking {
                manager.startUpdatingLocation()
                if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
            } else { manager.requestLocation() }
        case .denied, .restricted:
            stop()
            latest = nil
            message = "无法获取定位权限。可手选起点，或在系统设置中允许使用期间定位。"
        @unknown default:
            stop()
            message = "设备定位暂不可用。"
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard requested else { return }
        message = "定位暂不可用，可移至室外重试。"
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard requested, let fix = locations.last else { return }
        guard fix.horizontalAccuracy >= 0, fix.horizontalAccuracy <= 50, abs(fix.timestamp.timeIntervalSinceNow) < 20 else {
            message = "定位精度不足，请移至室外或启用精确位置。"
            return
        }
        latest = fix
        message = nil
        if !tracking { requested = false }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard tracking, newHeading.headingAccuracy >= 0 else { return }
        heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : nil
    }
}

private extension CLLocation {
    var mapPoint: CampusCoordinate { .init(coordinate.longitude, coordinate.latitude) }
}

private struct CampusMapViewport {
    var center: CampusCoordinate
    var span: Double  // Horizontal span in metres. Uniform scale keeps the map north-up.
    init(site: CampusMapSite) {
        let b = site.bounds
        center = .init((b[0] + b[2]) / 2, (b[1] + b[3]) / 2)
        span = max(CampusCoordinate(b[0], center.lat).distance(to: .init(b[2], center.lat)), (b[3] - b[1]) * 111_195) * 1.13
    }
    init(center: CampusCoordinate, span: Double) { self.center = center; self.span = span }
}

private struct CampusDrawing: View {
    let site: CampusMapSite
    let destination: CampusMapPlace?
    let origin: CampusCoordinate?
    let location: CampusCoordinate?
    let heading: Double?
    let route: CampusMapRoute?
    @Binding var camera: CampusMapViewport
    let choose: (CampusMapPlace) -> Void
    @Environment(\.colorScheme) private var scheme
    @GestureState private var pan = CGSize.zero
    @GestureState private var pinch: CGFloat = 1

    private func palette(_ light: Color, _ dark: Color) -> Color { scheme == .dark ? dark : light }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let scale = max(1, min(size.width, size.height)) / CGFloat(camera.span) * pinch
            let originScreen = CGPoint(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
            let longitudeMetres = 111_195 * cos(camera.center.lat * .pi / 180)
            let project: (CampusCoordinate) -> CGPoint = { point in
                .init(x: originScreen.x + CGFloat((point.lon - camera.center.lon) * longitudeMetres) * scale,
                      y: originScreen.y - CGFloat((point.lat - camera.center.lat) * 111_195) * scale)
            }
            Canvas { context, _ in
                let background = palette(Color(red: 0.94, green: 0.95, blue: 0.93), Color(white: 0.12))
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))
                func path(_ points: [CampusCoordinate], closed: Bool) -> Path {
                    Path { p in
                        guard let first = points.first else { return }
                        p.move(to: project(first))
                        for point in points.dropFirst() { p.addLine(to: project(point)) }
                        if closed { p.closeSubpath() }
                    }
                }
                for kind in ["area", "water", "field", "building", "path", "road"] {
                    for shape in site.geometry where shape.kind == kind {
                        if kind == "path" || kind == "road" {
                            let line = path(shape.points, closed: false)
                            let width = min(12, max(kind == "road" ? 2 : 1, scale * (kind == "road" ? 6 : 2.4)))
                            context.stroke(line, with: .color(palette(.gray.opacity(0.45), .gray.opacity(0.7))), lineWidth: width + 1)
                            context.stroke(line, with: .color(palette(.white, Color(white: 0.35))), lineWidth: width)
                        } else {
                            let fill: Color
                            switch kind {
                            case "area": fill = palette(Color(red: 0.89, green: 0.93, blue: 0.87), Color(red: 0.16, green: 0.21, blue: 0.18))
                            case "field": fill = .green.opacity(0.30)
                            case "water": fill = .cyan.opacity(0.38)
                            default: fill = palette(Color(red: 0.80, green: 0.80, blue: 0.76), Color(white: 0.33))
                            }
                            let outline = path(shape.points, closed: true)
                            context.fill(outline, with: .color(fill))
                            context.stroke(outline, with: .color(.gray.opacity(0.28)), lineWidth: 0.65)
                        }
                    }
                }
                func circle(_ point: CampusCoordinate, radius: CGFloat, color: Color) {
                    let pos = project(point)
                    let dot = Path(ellipseIn: CGRect(x: pos.x - radius, y: pos.y - radius, width: radius * 2, height: radius * 2))
                    context.fill(dot, with: .color(color))
                    context.stroke(dot, with: .color(.white), lineWidth: radius > 4 ? 2 : 1)
                }
                var occupied: [CGRect] = []
                for place in site.places where !place.isEntrance && place.id != destination?.id {
                    guard let coordinate = place.point else { continue }
                    let p = project(coordinate)
                    guard CGRect(origin: .zero, size: size).contains(p) else { continue }
                    circle(coordinate, radius: scale > 0.9 ? 3 : 2, color: .teal)
                    guard scale > 0.52 || ["gate", "library"].contains(place.kind) else { continue }
                    let rect = CGRect(x: p.x + 5, y: p.y - 8, width: CGFloat(place.name.count) * 11, height: 16)
                    guard !occupied.contains(where: { $0.intersects(rect) }) else { continue }
                    occupied.append(rect)
                    context.draw(Text(place.name).font(.system(size: 10, weight: .medium)).foregroundColor(.primary),
                                 at: CGPoint(x: rect.minX, y: p.y), anchor: .leading)
                }
                if let route {
                    // A single path per contiguous mode keeps the walking dash pattern across short graph edges.
                    var line = Path()
                    var layer: CampusTravelMode?
                    func stroke(_ mode: CampusTravelMode, _ line: Path) {
                        let mixed = mode == .walk && route.legs.contains { $0.mode == .bike }
                        context.stroke(line, with: .color(mixed ? .orange : .blue),
                                       style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: mixed ? [6, 6] : []))
                    }
                    for leg in route.legs {
                        if layer != leg.mode {
                            if let layer { stroke(layer, line); circle(leg.from, radius: 5, color: .orange) }
                            line = Path()
                            line.move(to: project(leg.from))
                            layer = leg.mode
                        }
                        line.addLine(to: project(leg.to))
                    }
                    if let layer { stroke(layer, line) }
                }
                if let origin { circle(origin, radius: 6, color: .green) }
                if let marker = destination?.point { circle(marker, radius: 8, color: .red) }
                if let location { circle(location, radius: 6, color: .blue) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).updating($pan) { drag, state, _ in state = drag.translation }
                .onEnded { drag in
                    camera.center = .init(camera.center.lon - Double(drag.translation.width / scale) / longitudeMetres,
                                          camera.center.lat + Double(drag.translation.height / scale) / 111_195)
                })
            .simultaneousGesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { value in camera.span = min(4_500, max(75, camera.span / Double(value.magnification))) })
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                let hits = site.places.compactMap { place -> (CampusMapPlace, CGFloat)? in
                    guard !place.isEntrance, let point = place.point else { return nil }
                    let p = project(point)
                    let distance = hypot(p.x - tap.location.x, p.y - tap.location.y)
                    return distance <= 24 ? (place, distance) : nil
                }
                if let closest = hits.min(by: { $0.1 < $1.1 }) { choose(closest.0) }
            })
            .accessibilityLabel("\(site.name)校园地图，可使用搜索选择地点")
            .overlay(alignment: .topLeading) {
                VStack(spacing: 2) {
                    Image(systemName: heading == nil ? "arrow.up" : "location.north.fill")
                        .rotationEffect(.degrees(heading ?? 0))
                    Text(heading == nil ? "北" : "航向").font(.caption2)
                }
                .padding(7).background(.regularMaterial, in: Capsule()).padding(8)
                .accessibilityLabel(heading.map { "设备航向\(Int($0))度" } ?? "地图正北朝上")
            }
            .overlay(alignment: .topTrailing) {
                VStack(spacing: 13) {
                    Button { camera.span = max(75, camera.span / 1.65) } label: { Image(systemName: "plus") }.accessibilityLabel("放大地图")
                    Button { camera.span = min(4_500, camera.span * 1.65) } label: { Image(systemName: "minus") }.accessibilityLabel("缩小地图")
                    Button { camera = .init(site: site) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.accessibilityLabel("显示全校区")
                }.padding(9).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                Link("© OpenStreetMap contributors · ODbL 1.0", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    .font(.caption2).padding(.horizontal, 5).background(.regularMaterial)
            }
        }
        .clipped()
    }
}

struct CampusMapView: View {
    private enum SearchFor: String, Identifiable {
        case origin, destination
        var id: String { rawValue }
    }
    private let query: String
    private let targetCampusID: String?
    private let targetPlaceID: String?
    @StateObject private var location = CampusMapLocation()
    @Environment(\.scenePhase) private var phase
    @State private var atlas: CampusMapAtlas?
    @State private var loadError: String?
    @State private var campusID = "tdw"
    @State private var destination: CampusMapPlace?
    @State private var originPlace: CampusMapPlace?
    @State private var deviceOrigin = false
    @State private var needsFix = false
    @State private var searchFor: SearchFor?
    @State private var searchText = ""
    @State private var camera = CampusMapViewport(center: .init(0, 0), span: 1200)
    @State private var mode = CampusTravelMode.walk
    @State private var route: CampusMapRoute?
    @State private var alternatives: [CampusMapRoute] = []
    @State private var choice = 0
    @State private var routeMessage: String?
    @State private var computing = false
    @State private var requestID = UUID()
    @State private var navigating = false
    @State private var progress: CampusMapRoute.Progress?
    @State private var offRoadCount = 0
    @State private var followMode: CampusTravelMode = .walk
    @State private var lastReplan = Date.distantPast

    init(query: String = "") {
        self.query = query
        targetCampusID = nil
        targetPlaceID = nil
    }

    init(campusID: String, placeID: String) {
        query = ""
        targetCampusID = campusID
        targetPlaceID = placeID
    }
    private var site: CampusMapSite? { atlas?.campuses.first { $0.id == campusID } }
    private var origin: CampusCoordinate? { deviceOrigin ? location.latest?.mapPoint : originPlace?.point }

    var body: some View {
        Group {
            if let atlas, let site {
                VStack(spacing: 8) {
                    Picker("校区", selection: Binding(get: { campusID }, set: { id in
                        if let next = atlas.campuses.first(where: { $0.id == id }) { switchCampus(next) }
                    })) {
                        ForEach(atlas.campuses) { campus in Text(campus.name).tag(campus.id) }
                    }
                    .pickerStyle(.segmented).padding(.horizontal)
                    HStack {
                        Button { openSearch(.destination) } label: {
                            Label(destination?.name ?? "搜索校园地点", systemImage: "magnifyingglass").lineLimit(1)
                        }
                        .accessibilityIdentifier("campus-map-search")
                        Spacer()
                        Button { locate() } label: { Label("定位", systemImage: "location") }
                    }.padding(.horizontal)
                    CampusDrawing(site: site, destination: destination, origin: origin, location: location.latest?.mapPoint,
                                  heading: location.heading, route: route, camera: $camera) { place in select(place, in: site) }
                        .frame(minHeight: 100, maxHeight: .infinity)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            controls(site)
                            if let message = location.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                            if let routeMessage { Text(routeMessage).font(.footnote).accessibilityIdentifier("campus-map-status") }
                            if site.id == "gzk" {
                                Text("古镇口西区已录道路较少，部分楼栋之间尚无法算路。").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal).padding(.vertical, 4)
                    }
                    .frame(maxHeight: navigating || route != nil ? 235 : 175)
                }
            } else if let loadError {
                ContentUnavailableView("校园地图无法打开", systemImage: "map", description: Text(loadError))
            } else { ProgressView("正在载入离线地图…") }
        }
        .navigationTitle("校园地图")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $searchFor) { purpose in searchSheet(purpose) }
        .task {
            guard atlas == nil else { return }
            do {
                let value = try await Task.detached(priority: .userInitiated) { try CampusMapAtlas.load() }.value
                let preferred = UserDefaults.standard.string(forKey: "pocket.preferredCampus")
                guard !Task.isCancelled, let first = value.campuses.first(where: { $0.name == preferred })
                    ?? value.campuses.first(where: { $0.id == campusID }) else { return }
                atlas = value
                switchCampus(first)
                if let targetCampusID, let targetPlaceID {
                    if let campus = value.campuses.first(where: { $0.id == targetCampusID }),
                       let place = campus.places.first(where: { $0.id == targetPlaceID }) {
                        switchCampus(campus)
                        select(place, in: campus)
                    } else { routeMessage = "地图中未找到通讯录关联的地点，可搜索楼名。" }
                } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let hits = value.search(query)
                    if let hit = hits.first, hit.rank <= 2,
                       hits.dropFirst().first?.rank != hit.rank,
                       let found = value.campuses.first(where: { $0.id == hit.campusID }) {
                        switchCampus(found)
                        select(hit.place, in: found)
                    } else {
                        searchText = query
                        searchFor = .destination
                    }
                }
            } catch { loadError = error.localizedDescription }
        }
        .onChange(of: location.latest?.timestamp) { _, _ in if let fix = location.latest { handleLocation(fix) } }
        .onChange(of: location.message) { _, message in
            if let message, message.contains("权限") { stopGuidance(); routeMessage = message }
        }
        .onChange(of: phase) { _, new in
            if new == .background { stopGuidance(); needsFix = false }
        }
        .onDisappear { stopGuidance(); clearRoute(); needsFix = false }
    }

    @ViewBuilder private func controls(_ site: CampusMapSite) -> some View {
        if !navigating {
            Button { openSearch(.origin) } label: {
                Label("起点 · " + (deviceOrigin ? "当前位置" : originPlace?.name ?? "选择地点"), systemImage: "smallcircle.filled.circle")
                    .lineLimit(2)
            }
            HStack {
                Picker("出行方式", selection: $mode) {
                    ForEach(CampusTravelMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                .onChange(of: mode) { _, _ in clearRoute() }
                Button("规划路线") { calculate() }
                    .campusActionStyle(prominent: true).disabled(destination == nil || origin == nil || computing)
                    .accessibilityIdentifier("campus-map-plan")
            }
        }
        if computing { ProgressView("正在计算校内路线…").font(.footnote) }
        if let route {
            if !navigating && alternatives.count > 1 {
                Picker("路线方案", selection: Binding(get: { choice }, set: { index in
                    guard alternatives.indices.contains(index) else { return }
                    choice = index
                    self.route = alternatives[index]
                    showEntireRoute(alternatives[index])
                })) {
                    ForEach(alternatives.indices, id: \.self) { index in
                        Text(index == 0 ? "推荐" : "方案 \(index + 1)").tag(index)
                    }
                }.pickerStyle(.segmented)
            }
            if navigating {
                HStack {
                    Text(progress?.cue ?? "正在匹配当前位置…").font(.headline)
                    Spacer()
                    Button("结束导航") { stopGuidance(); routeMessage = "导航已结束。" }
                }
                Text("\(destination?.name ?? "") · 剩余约 \(distance(progress?.remaining ?? route.meters))")
            } else {
                HStack {
                    Text("\(distance(route.meters)) · 约 \(max(1, Int(ceil(route.seconds / 60)))) 分钟").font(.headline)
                    Spacer()
                    Button("开始导航") {
                        followMode = mode
                        navigating = true
                        needsFix = true
                        routeMessage = "从最新定位开始导航。"
                        location.request(continuous: true)
                    }
                    .disabled(computing)
                }
            }
            if mode == .bike, route.walkingMeters > 0 {
                Text("骑行 \(distance(route.meters - route.walkingMeters)) · 步行 \(distance(route.walkingMeters))").font(.footnote)
            }
            Text("路线终点 · \(route.endpoint)").font(.footnote).foregroundStyle(.secondary)
        } else if navigating {
            Button("结束导航") { stopGuidance() }
        } else if destination == nil {
            Text("可点选地图上的地点，或搜索楼名、场馆与校门。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func distance(_ metres: Double) -> String {
        metres < 1000 ? "\(Int(max(0, metres).rounded())) 米" : String(format: "%.1f 公里", metres / 1000)
    }

    private func searchSheet(_ purpose: SearchFor) -> some View {
        NavigationStack {
            let hits = atlas?.search(searchText, campusID: purpose == .origin || searchText.isEmpty ? campusID : nil) ?? []
            List {
                if purpose == .origin {
                    Button { searchFor = nil; locate() } label: { Label("使用当前位置", systemImage: "location.fill") }
                }
                if hits.isEmpty { Text("未找到地点，可尝试仅输入楼名。").foregroundStyle(.secondary) }
                ForEach(hits) { hit in
                    Button {
                        guard let campus = atlas?.campuses.first(where: { $0.id == hit.campusID }) else { return }
                        if campusID != campus.id { switchCampus(campus) }
                        if purpose == .origin {
                            stopGuidance()
                            deviceOrigin = false
                            originPlace = hit.place
                            clearRoute()
                        } else { select(hit.place, in: campus) }
                        searchFor = nil
                    } label: {
                        VStack(alignment: .leading) {
                            Text(hit.place.name)
                            Text([hit.campusName, hit.place.region, hit.place.category].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "楼名、别名或地点")
            .navigationTitle(purpose == .origin ? "选择起点" : "选择目的地")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { searchFor = nil } } }
        }
    }

    private func openSearch(_ purpose: SearchFor) {
        searchText = ""
        searchFor = purpose
    }

    private func switchCampus(_ site: CampusMapSite) {
        stopGuidance()
        clearRoute()
        needsFix = false
        campusID = site.id
        originPlace = site.places.first { $0.kind == "gate" && $0.name == "南门" } ?? site.places.first { $0.kind == "gate" }
        deviceOrigin = false
        destination = nil
        camera = .init(site: site)
    }

    private func select(_ place: CampusMapPlace, in site: CampusMapSite) {
        stopGuidance()
        clearRoute()
        needsFix = false
        destination = place
        if let marker = place.point {
            camera = .init(center: marker, span: 500)
        } else { routeMessage = "该地点尚无可显示的坐标。" }
    }

    private func clearRoute() {
        requestID = UUID()
        route = nil
        alternatives = []
        choice = 0
        progress = nil
        computing = false
        routeMessage = nil
    }

    private func stopGuidance() {
        navigating = false
        needsFix = false
        offRoadCount = 0
        progress = nil
        location.stop()
        if computing {
            requestID = UUID()
            computing = false
        }
    }

    private func locate() {
        stopGuidance()
        needsFix = true
        location.request(continuous: false)
    }

    private func handleLocation(_ fix: CLLocation) {
        guard needsFix || navigating, let atlas, let current = site else { return }
        let point = fix.mapPoint
        if needsFix {
            guard let campus = atlas.campuses.first(where: { $0.contains(point) }) else {
                stopGuidance()
                routeMessage = "当前位置在已录校园范围外，可选择校内地点作为起点。"
                return
            }
            if campus.id != current.id {
                if navigating || destination != nil {
                    stopGuidance()
                    routeMessage = "当前位置在\(campus.name)，与所选目的地不在同一校区。"
                    return
                }
                switchCampus(campus)
            }
            needsFix = false
            deviceOrigin = true
            originPlace = nil
            let preferred = choice > 0 ? route : nil
            clearRoute()
            camera = .init(center: point, span: 400)
            if navigating { calculate(at: point, following: true, preferred: preferred) }
            return
        }
        guard navigating, !computing, let route else { return }
        let movingCourse = fix.speed > 0.8 && fix.course >= 0 ? fix.course : nil
        guard let next = route.progress(at: point, previousRemaining: progress?.remaining, heading: movingCourse) else { return }
        camera.center = point
        if next.distanceFromRoad > max(20, fix.horizontalAccuracy * 1.2) {
            offRoadCount += 1
            if offRoadCount >= 2 && Date().timeIntervalSince(lastReplan) > 8 {
                offRoadCount = 0
                routeMessage = "已偏离路线，正在从当前位置重新规划。"
                calculate(at: point, following: true)
            }
            return
        }
        offRoadCount = 0
        progress = next
        if next.mode == .walk { followMode = .walk }
        if next.remaining <= 10, next.distanceFromRoad <= 15 {
            stopGuidance()
            routeMessage = "已到达\(route.endpoint)。"
        }
    }

    private func showEntireRoute(_ route: CampusMapRoute) {
        guard let first = route.legs.first else { return }
        let points = [first.from] + route.legs.map(\.to)
        let lon = points.map(\.lon), lat = points.map(\.lat)
        let a = CampusCoordinate(lon.min()!, lat.min()!), b = CampusCoordinate(lon.max()!, lat.max()!)
        camera = .init(center: .init((a.lon + b.lon) / 2, (a.lat + b.lat) / 2), span: max(150, a.distance(to: b) * 1.22))
    }

    private func calculate(at coordinate: CampusCoordinate? = nil, following: Bool = false, preferred: CampusMapRoute? = nil) {
        guard let site, let destination, let start = coordinate ?? origin else { return }
        if !following && deviceOrigin && (location.latest.map { abs($0.timestamp.timeIntervalSinceNow) > 30 } ?? true) {
            clearRoute()
            locate()
            routeMessage = "正在刷新定位，更新后可重新规划。"
            return
        }
        let id = UUID()
        requestID = id
        let selectedMode = following ? followMode : mode
        let source = deviceOrigin ? nil : originPlace
        computing = true
        if following { lastReplan = Date() }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[CampusMapRoute], Error> in
                Result { try CampusMapRouter(site: site).routes(from: start, originPlace: source, to: destination,
                                                                mode: selectedMode, limit: following && preferred == nil ? 1 : 3) }
            }.value
            guard id == requestID else { return }
            computing = false
            switch result {
            case .success(let routes):
                alternatives = routes
                if let preferred {
                    let requested = Set(preferred.legs)
                    let overlaps = routes.map { $0.legs.filter(requested.contains).reduce(0) { $0 + $1.length } }
                    choice = overlaps.firstIndex(of: overlaps.max() ?? 0) ?? 0
                } else { choice = 0 }
                let value = routes[choice]
                route = value
                progress = nil
                routeMessage = value.indoorStart ? "从楼内前往已标注的室外接路点后，沿路线行进。" : nil
                if following {
                    camera = .init(center: start, span: 300)
                    progress = value.progress(at: start)
                } else { showEntireRoute(value) }
            case .failure(let error):
                if following { stopGuidance() }
                route = nil
                routeMessage = error.localizedDescription
            }
        }
    }
}
