import SwiftUI

/// What to scan: the startup disk, the home folder and other local disks, one big row each, and Choose Folder.
struct StartScreen: View {
    @Environment(ScanModel.self) private var model
    @Environment(Browser.self) private var browser

    var body: some View {
        // Centered in the window; scrolls only when there are more disks than fit.
        GeometryReader { proxy in
        ScrollView {
            VStack(spacing: 20) {
                if !model.places.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(model.places.enumerated()), id: \.element.id) { index, place in
                            if index > 0 { Divider().padding(.leading, 64) }
                            PlaceRow(place: place) { browser.scan(place.url) }
                        }
                    }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                }
                Button("Choose Folder…") { browser.chooseFolder() }
                    .controlSize(.large)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 32)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        }
        .onAppear { model.refreshPlaces() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            model.refreshPlaces()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            model.refreshPlaces()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            model.refreshPlaces()
        }
    }
}

/// One place: its icon, its name, and for a disk how full it is.
private struct PlaceRow: View {
    let place: Place
    let action: () -> Void

    var body: some View {
        let capacity = Wording.capacity(total: place.total, free: place.free)
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: Wording.symbol(for: place.kind))
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 38)
                VStack(alignment: .leading, spacing: 6) {
                    Text(place.name)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let capacity {
                        CapacityBar(used: capacity.used)
                        Text(capacity.text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Home folder")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel(place.name)
        .accessibilityValue(capacity?.text ?? "Home folder")
        .help(place.url.path)
    }
}

/// A row that lights up under the pointer and darkens while pressed. The start screen and the list of
/// folders not scanned use it.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Lit(configuration: configuration)
    }

    private struct Lit: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.06 : 0)))
                .onHover { hovering = $0 }
        }
    }
}

/// How much of a disk is used, as a bar.
private struct CapacityBar: View {
    let used: Double

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(proxy.size.width * used, used > 0 ? 6 : 0))
                }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
