import SwiftUI

/// Draws black rectangles over a picture before it is sent. The rectangles are burnt into the pixels by the SDK
/// (see `ImageSanitizer`); this view only collects them as normalized rectangles of the upright picture.
struct RedactionEditor: View {
    let imageData: Data
    @State var redactions: [CGRect]
    let onDone: ([CGRect]) -> Void
    let onCancel: () -> Void

    @State private var current: CGRect?
    @State private var start: CGPoint?
    private let cgImage: CGImage?

    init(imageData: Data, redactions: [CGRect], onDone: @escaping ([CGRect]) -> Void, onCancel: @escaping () -> Void) {
        self.imageData = imageData
        _redactions = State(initialValue: redactions)
        self.onDone = onDone
        self.onCancel = onCancel
        cgImage = uprightImage(from: imageData)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text(tr("Drag over anything you do not want to share, such as names or numbers. Covered areas are removed from the picture before it is sent."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .fixedSize(horizontal: false, vertical: true)

                GeometryReader { proxy in
                    if let cgImage {
                        let fit = fittedSize(image: CGSize(width: cgImage.width, height: cgImage.height), in: proxy.size)
                        ZStack(alignment: .topLeading) {
                            Image(decorative: cgImage, scale: 1)
                                .resizable()
                                .frame(width: fit.width, height: fit.height)
                            ForEach(Array(allRects().enumerated()), id: \.offset) { _, rect in
                                Rectangle()
                                    .fill(Color.black)
                                    .frame(width: rect.width * fit.width, height: rect.height * fit.height)
                                    .offset(x: rect.minX * fit.width, y: rect.minY * fit.height)
                            }
                        }
                        .frame(width: fit.width, height: fit.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let origin = start ?? clamp(value.startLocation, fit)
                                    start = origin
                                    current = normalizedRect(from: origin, to: clamp(value.location, fit), size: fit)
                                }
                                .onEnded { _ in
                                    if let current, current.width > 0.004, current.height > 0.004 { redactions.append(current) }
                                    current = nil
                                    start = nil
                                }
                        )
                        .overlay(Rectangle().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 0.5))
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                        .accessibilityLabel(tr("Picture. Drag to cover areas."))
                    } else {
                        ContentUnavailableView(tr("The picture could not be read."), systemImage: "photo")
                    }
                }
                .padding(.horizontal)
            }
            .navigationTitle(tr("Cover areas"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("Cancel"), action: onCancel)
                }
                ToolbarItemGroup(placement: bottomPlacement) {
                    Button(tr("Undo"), systemImage: "arrow.uturn.backward") { _ = redactions.popLast() }
                        .disabled(redactions.isEmpty)
                    Spacer()
                    Button(tr("Clear all"), systemImage: "trash") { redactions.removeAll() }
                        .disabled(redactions.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Done")) { onDone(redactions) }
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var bottomPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .bottomBar
        #else
        .automatic
        #endif
    }

    private func allRects() -> [CGRect] { redactions + (current.map { [$0] } ?? []) }

    private func fittedSize(image: CGSize, in container: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / image.width, container.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    private func clamp(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), size.width), y: min(max(point.y, 0), size.height))
    }

    private func normalizedRect(from a: CGPoint, to b: CGPoint, size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGRect(x: min(a.x, b.x) / size.width, y: min(a.y, b.y) / size.height,
                      width: abs(a.x - b.x) / size.width, height: abs(a.y - b.y) / size.height)
    }
}
