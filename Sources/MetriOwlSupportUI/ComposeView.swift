import MetriOwlSupport
import PhotosUI
import SwiftUI

/// A picture the user added, with the areas they covered.
struct PickedImage: Identifiable, Equatable {
    let id = UUID()
    var data: Data
    var redactions: [CGRect] = []

    var draft: DraftImage { DraftImage(data: data, redactions: redactions) }
}

enum ComposeResult {
    case sent(String)
    case queued
    case cancelled
}

/// Write a new conversation: category, text, pictures, switch for diagnostics.
struct ComposeView: View {
    var prepared: SupportModel.PreparedReport?
    let onFinished: (ComposeResult) -> Void

    @State private var category: ConversationCategory = .problem
    @State private var subject = ""
    @State private var text = ""
    @State private var images: [PickedImage] = []
    @State private var diagnostics = true
    @State private var selection: [PhotosPickerItem] = []
    @State private var redacting: PickedImage?
    @State private var isSending = false
    @State private var errorText: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                Picker(selection: $category) {
                    ForEach(ConversationCategory.allCases, id: \.self) { category in
                        Label(category.title, systemImage: category.symbol).tag(category)
                    }
                } label: {
                    Text(tr("What is it about?"))
                }
                TextField(tr("Subject (optional)"), text: $subject)
                    .submitLabel(.next)
                if subject.count > DraftLimits.subject {
                    Label(tr("The subject can have at most 200 characters."), systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.red)
                }
            }

            Section {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $text)
                        .focused($focused)
                        .frame(minHeight: 140)
                        .accessibilityLabel(tr("Your message"))
                    if text.isEmpty {
                        Text(tr("Describe what happened or what you would like to see."))
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            } footer: {
                Text("\(text.count) / \(DraftLimits.body)").font(.caption).foregroundStyle(text.count > DraftLimits.body ? Color.red : Color.secondary)
            }

            Section {
                AttachmentStrip(images: $images, selection: $selection, errorText: $errorText, onRedact: { redacting = $0 })
            } header: {
                Text(tr("Pictures"))
            } footer: {
                Text(tr("Up to 5 pictures. Location and other photo data are removed before sending."))
            }

            Section {
                Toggle(isOn: $diagnostics) {
                    Text(tr("Send diagnostic data"))
                }
            } footer: {
                Text(tr("Adds the app version, device model, system version, recent app events and errors, so that the team can find the cause faster. No contents of your account. You can switch this off."))
            }

            if let errorText {
                Section { Text(errorText).foregroundStyle(.red).accessibilityLabel(tr("Error") + ": " + errorText) }
            }
        }
        .disabled(isSending)
        .navigationTitle(tr("New conversation"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(tr("Cancel")) { onFinished(.cancelled) }.disabled(isSending)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await send() }
                } label: {
                    if isSending { ProgressView() } else { Text(tr("Send")) }
                }
                .disabled(!canSend)
            }
        }
        .onAppear {
            guard let prepared, images.isEmpty, text.isEmpty else { return }
            category = prepared.category
            text = prepared.message
            if let screenshot = prepared.screenshot { images = [PickedImage(data: screenshot)] }
        }
        .sheet(item: $redacting) { image in
            RedactionEditor(imageData: image.data, redactions: image.redactions) { rects in
                if let index = images.firstIndex(where: { $0.id == image.id }) { images[index].redactions = rects }
                redacting = nil
            } onCancel: {
                redacting = nil
            }
        }
    }

    private var canSend: Bool {
        !isSending && selection.isEmpty && subject.count <= DraftLimits.subject && text.count <= DraftLimits.body
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    private func send() async {
        guard canSend else { return }
        isSending = true
        errorText = nil
        defer { isSending = false }
        let draft = NewConversationDraft(category: category, subject: subject, body: text, images: images.map(\.draft),
                                         diagnosticsConsent: diagnostics, sessionID: prepared?.sessionID)
        do {
            switch try await SupportCenter.shared.createConversation(draft) {
            case let .sent(conversation): onFinished(.sent(conversation.id))
            case .queued: onFinished(.queued)
            }
            await SupportModel.shared.reloadConversations()
        } catch let error as SupportError {
            errorText = error.errorDescription
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// Thumbnails with a menu (cover areas, remove) and the button to add pictures.
struct AttachmentStrip: View {
    @Binding var images: [PickedImage]
    @Binding var selection: [PhotosPickerItem]
    @Binding var errorText: String?
    let onRedact: (PickedImage) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(images) { image in
                    Thumbnail(image: image, onRedact: { onRedact(image) }, onRemove: { images.removeAll { $0.id == image.id } })
                }
                if !selection.isEmpty {
                    ProgressView().frame(width: 84, height: 84)
                } else if images.count < DraftLimits.images {
                    PhotosPicker(selection: $selection, maxSelectionCount: DraftLimits.images - images.count, matching: .images) {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.badge.plus").font(.title2)
                            Text(tr("Add picture")).font(.caption2)
                        }
                        .frame(width: 84, height: 84)
                        .background(Palette.tertiaryBackground, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
        .task(id: selection) {
            guard !selection.isEmpty else { return }
            var loaded: [PickedImage] = []
            for item in selection.prefix(DraftLimits.images - images.count) {
                let data = try? await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled else { return }
                if let data {
                    loaded.append(PickedImage(data: data))
                } else {
                    errorText = tr("The picture could not be read.")
                }
            }
            images.append(contentsOf: loaded)
            selection = []
        }
    }

    private struct Thumbnail: View {
        let image: PickedImage
        let onRedact: () -> Void
        let onRemove: () -> Void

        var body: some View {
            Menu {
                Button(tr("Cover areas"), systemImage: "rectangle.dashed.badge.record", action: onRedact)
                Button(tr("Remove"), systemImage: "trash", role: .destructive, action: onRemove)
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    if let cg = uprightImage(from: image.data, maxEdge: 300) {
                        Image(decorative: cg, scale: 1).resizable().scaledToFill()
                            .frame(width: 84, height: 84).clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        RoundedRectangle(cornerRadius: 10).fill(Palette.tertiaryBackground).frame(width: 84, height: 84)
                    }
                    if !image.redactions.isEmpty {
                        Image(systemName: "rectangle.fill").foregroundStyle(.black)
                            .padding(3).background(.white, in: Circle()).padding(4)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel(image.redactions.isEmpty ? tr("Picture") : tr("Picture with covered areas"))
        }
    }
}
