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
                        if let chosen {
                            Marker("Chosen spot", systemImage: "mappin", coordinate: chosen)
                                .tint(.blue)
                        }
                    }
                    .mapControls {
                        MapUserLocationButton()
                        MapCompass()
                    }
                    .onTapGesture { point in
                        if let coordinate = proxy.convert(point, from: .local) {
                            chosen = coordinate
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
            statusLine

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
        chosen = coordinate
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
