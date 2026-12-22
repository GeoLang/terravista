import SwiftUI
import TerraVista

private struct SampleMap: UIViewRepresentable {
    let map: MapView

    func makeUIView(context: Context) -> MapView { map }

    func updateUIView(_ map: MapView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var model = SampleModel()

    var body: some View {
        ZStack {
            SampleMap(map: model.map).ignoresSafeArea()
            VStack {
                readout
                Spacer()
                HStack {
                    Spacer()
                    mapControls
                }
                Spacer()
                actions
            }
        }
        .alert(
            model.regionOffer?.isTooLarge == true ? "Region too large" : "Save this view?",
            isPresented: Binding(
                get: { model.regionOffer != nil },
                set: { isPresented in if !isPresented { model.regionOffer = nil } }),
            presenting: model.regionOffer
        ) { offer in
            if offer.isTooLarge {
                Button("OK", role: .cancel) {}
            } else {
                Button("Download") { model.startDownload(offer) }
                Button("Cancel", role: .cancel) {}
            }
        } message: { offer in
            Text(offer.summary)
        }
    }

    private var readout: some View {
        Text(model.readout)
            .font(.system(size: 13, design: .monospaced))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.black.opacity(0.67))
    }

    private var mapControls: some View {
        VStack(spacing: 8) {
            Button { model.zoom(by: 1) } label: { Image(systemName: "plus") }
                .accessibilityLabel("Zoom in")
            Button { model.zoom(by: -1) } label: { Image(systemName: "minus") }
                .accessibilityLabel("Zoom out")
            Button { model.faceNorth() } label: {
                Image(systemName: "location.north.line.fill")
                    .rotationEffect(.degrees(-model.bearing))
            }
            .accessibilityLabel("Compass, tap to face north")
            Button { model.toggleLocation() } label: {
                Image(systemName: model.isLocating ? "location.fill" : "location")
            }
            .accessibilityLabel(model.isLocating ? "Stop following my location" : "My location")
        }
        .buttonStyle(.borderedProminent)
        .padding(.trailing, 16)
    }

    private var actions: some View {
        HStack {
            Button(model.isWalking ? "Stop" : "Navigate") { model.toggleWalk() }
            Button(model.isVectorOn ? "Raster" : "Vector") { model.toggleVectorLayer() }
            Button(regionButtonTitle) { model.regionButtonTapped() }
            Menu("Basemap") {
                Picker("Basemap", selection: $model.basemap) {
                    ForEach(basemaps, id: \.self) { Text($0.name) }
                }
            }
        }
        .font(.footnote)
        .buttonStyle(.borderedProminent)
        .menuStyle(.button)
        .padding(8)
    }

    private var regionButtonTitle: String {
        if model.download != nil { return "Cancel" }
        return model.hasSavedRegion ? "Delete region" : "Save view"
    }
}
