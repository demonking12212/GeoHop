import MapKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var chosen: CLLocationCoordinate2D?
    @State private var searchText = ""
    @State private var searchMessage: String?
    @State private var showSetup = false
    @State private var showCoordinates = false

    // Drive mode
    enum Mode: String, CaseIterable { case teleport = "Teleport", drive = "Drive" }
    enum Pace: String, CaseIterable { case walk = "Walk", bike = "Bike", drive = "Drive", custom = "Custom" }
    @State private var mode: Mode = .teleport
    @State private var driveStart: CLLocationCoordinate2D?
    @State private var driveEnd: CLLocationCoordinate2D?
    @State private var plan: RoutePlanner.Plan?
    @State private var planning = false
    @State private var pace: Pace = .drive
    @State private var customKmh: Double = 30

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                MapReader { proxy in
                    Map(position: $camera) {
                        UserAnnotation()
                        if let fake = model.fakeLocation {
                            Marker("Fake location", systemImage: "location.fill", coordinate: fake)
                                .tint(.red)
                        }
                        if mode == .teleport, let chosen {
                            Marker("Chosen spot", systemImage: "mappin", coordinate: chosen)
                                .tint(.blue)
                        }
                        if mode == .drive {
                            if let plan {
                                MapPolyline(coordinates: plan.path)
                                    .stroke(.blue, lineWidth: 5)
                            }
                            if let driveStart {
                                Marker("Start", systemImage: "flag", coordinate: driveStart)
                                    .tint(.green)
                            }
                            if let driveEnd {
                                Marker("Destination", systemImage: "flag.checkered", coordinate: driveEnd)
                                    .tint(.purple)
                            }
                        }
                    }
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                    }
                    .onTapGesture { point in
                        if let coordinate = proxy.convert(point, from: .local) {
                            pick(coordinate)
                        }
                    }
                }
                .ignoresSafeArea(edges: .bottom)

                searchBar
            }
            .safeAreaInset(edge: .bottom) { controls }
            .navigationTitle("GeoHop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSetup = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Setup")
                }
            }
            .sheet(isPresented: $showSetup) {
                SetupView()
                    .environmentObject(model)
            }
            .sheet(isPresented: $showCoordinates) {
                CoordinateEntryView { coordinate in
                    choose(coordinate)
                }
                .presentationDetents([.medium])
            }
            .onChange(of: mode) { _, newMode in
                // Start driving from wherever the fake location is now.
                if newMode == .drive, driveStart == nil, let fake = model.fakeLocation {
                    driveStart = fake
                }
            }
            .onAppear {
                KeepAlive.shared.requestLocationPermission()
                if !model.isPaired { showSetup = true }
            }
        }
    }

    private var searchBar: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search a place or address", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit(search)
                Button {
                    showCoordinates = true
                } label: {
                    Image(systemName: "number")
                }
                .accessibilityLabel("Type coordinates")
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

            if let searchMessage {
                Text(searchMessage)
                    .font(.footnote)
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(model.driveState == .driving || model.driveState == .paused)

            statusLine

            if mode == .teleport {
                teleportControls
            } else {
                driveControls
            }

            Button(role: .destructive) {
                model.resetLocation()
            } label: {
                Label("Back to Real Location", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(model.isBusy || !model.isPaired)
        }
        .padding()
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var teleportControls: some View {
            if let chosen {
                Text("Chosen spot: \(chosen.shortText)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("Tap the map, search, or type coordinates to choose a spot.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                if let chosen { model.setLocation(chosen) }
            } label: {
                Label("Set Location", systemImage: "location.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(chosen == nil || model.isBusy || !model.isPaired)
    }

    @ViewBuilder
    private var driveControls: some View {
        switch model.driveState {
        case .driving, .paused:
            VStack(spacing: 6) {
                ProgressView(value: model.driveDistance, total: max(model.driveLength, 1))
                Text("\(distanceText(model.driveDistance)) of \(distanceText(model.driveLength))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            paceControls
            HStack {
                if model.driveState == .driving {
                    Button { model.pauseDrive() } label: {
                        Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity)
                    }
                } else {
                    Button { model.resumeDrive() } label: {
                        Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                }
                Button { model.stopDrive() } label: {
                    Label("Stop Here", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

        case .idle, .finished:
            if model.driveState == .finished {
                Text("Arrived or stopped. The fake location stays here until you change it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Start: \(driveStart?.shortText ?? "tap the map")")
                Text("Destination: \(driveEnd?.shortText ?? (driveStart == nil ? "—" : "tap the map or search"))")
            }
            .font(.footnote.monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .leading)

            paceControls

            if let plan {
                Text("\(distanceText(plan.meters)) · about \(durationText(plan.meters / (kmh / 3.6)))"
                     + (plan.followsRoads ? "" : " · straight line (no road route found)"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Clear") {
                    driveStart = nil
                    driveEnd = nil
                    plan = nil
                    model.clearRoute()
                }
                .buttonStyle(.bordered)

                if let plan {
                    Button {
                        model.startDrive(path: plan.path, kmh: kmh)
                    } label: {
                        Label("Go", systemImage: "car.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy || !model.isPaired)
                } else {
                    Button {
                        planRoute()
                    } label: {
                        if planning {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Label("Plan Route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(driveStart == nil || driveEnd == nil || planning)
                }
            }
            .controlSize(.large)
        }
    }

    private var paceControls: some View {
        VStack(spacing: 6) {
            Picker("Speed", selection: $pace) {
                ForEach(Pace.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if pace == .custom {
                HStack {
                    Slider(value: $customKmh, in: 1...200, step: 1)
                    Text("\(Int(customKmh)) km/h").monospacedDigit().frame(width: 80, alignment: .trailing)
                }
            } else {
                Text("\(Int(kmh)) km/h").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: pace) { _, _ in paceChanged() }
        .onChange(of: customKmh) { _, _ in paceChanged() }
    }

    private var kmh: Double {
        switch pace {
        case .walk: return 5
        case .bike: return 16
        case .drive: return 50
        case .custom: return customKmh
        }
    }

    private func paceChanged() {
        model.setDriveSpeed(kmh: kmh)
        // Walking/biking and driving use different roads, so plan again.
        if model.driveState == .idle || model.driveState == .finished, plan != nil {
            plan = nil
        }
    }

    private func pick(_ coordinate: CLLocationCoordinate2D) {
        switch mode {
        case .teleport:
            chosen = coordinate
        case .drive:
            guard model.driveState != .driving, model.driveState != .paused else { return }
            plan = nil
            if driveStart == nil {
                driveStart = coordinate
            } else {
                driveEnd = coordinate
            }
        }
    }

    private func planRoute() {
        guard let start = driveStart, let end = driveEnd else { return }
        planning = true
        let walking = pace == .walk || pace == .bike
        Task {
            let result = await RoutePlanner.plan(from: start, to: end, walking: walking)
            await MainActor.run {
                plan = result
                planning = false
            }
        }
    }

    private func distanceText(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000) : "\(Int(meters)) m"
    }

    private func durationText(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    @ViewBuilder
    private var statusLine: some View {
        switch model.status {
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView()
                Text(text)
            }
            .font(.subheadline)
        case .active:
            if let fake = model.fakeLocation {
                Label("Phone location set to \(fake.shortText)", systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.green)
            }
        case .error(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            if !model.isPaired {
                Label("Not set up yet. Tap the gear button.", systemImage: "gearshape")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            } else if let fake = model.fakeLocation {
                Label("A fake location (\(fake.shortText)) may still be set.", systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else {
                Label("Using your real location", systemImage: "location")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func choose(_ coordinate: CLLocationCoordinate2D) {
        pick(coordinate)
        camera = .region(MKCoordinateRegion(center: coordinate,
                                            span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)))
    }

    private func search() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        if let coordinate = CoordinateEntryView.parse(query) {
            searchMessage = nil
            choose(coordinate)
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        MKLocalSearch(request: request).start { response, _ in
            DispatchQueue.main.async {
                if let item = response?.mapItems.first {
                    searchMessage = item.name
                    choose(item.placemark.coordinate)
                } else {
                    searchMessage = "Nothing found for “\(query)”."
                }
            }
        }
    }
}

struct CoordinateEntryView: View {
    let onChoose: (CLLocationCoordinate2D) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var showError = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. 48.85837, 2.29448", text: $text)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                } header: {
                    Text("Latitude, Longitude")
                } footer: {
                    Text("Tip: in Google Maps or Apple Maps, long-press a place to copy its coordinates, then paste them here.")
                }
                if showError {
                    Text("That doesn't look like coordinates. Use the format: latitude, longitude")
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Type Coordinates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use") {
                        if let coordinate = Self.parse(text) {
                            onChoose(coordinate)
                            dismiss()
                        } else {
                            showError = true
                        }
                    }
                }
            }
        }
    }

    /// Accepts "lat, lon", "lat lon" or "lat;lon".
    static func parse(_ text: String) -> CLLocationCoordinate2D? {
        let parts = text
            .components(separatedBy: CharacterSet(charactersIn: ",; ").union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
        guard parts.count == 2,
              let lat = Double(parts[0]), let lon = Double(parts[1]),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}
