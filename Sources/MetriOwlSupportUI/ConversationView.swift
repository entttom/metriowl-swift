import MetriOwlSupport
import PhotosUI
import SwiftUI

/// One conversation: the messages, an input bar, the rating of a resolved conversation.
struct ConversationView: View {
    let conversationID: String
    @Bindable var model: SupportModel = .shared

    @State private var conversation: Conversation?
    @State private var errorText: String?
    @State private var text = ""
    @State private var images: [PickedImage] = []
    @State private var selection: [PhotosPickerItem] = []
    @State private var redacting: PickedImage?
    @State private var isSending = false
    @State private var previewImage: CGImage?

    private var pendingHere: [PendingMessage] { model.pending.filter { $0.conversationID == conversationID } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    header
                    if let conversation {
                        ForEach(conversation.messages) { message in
                            MessageRow(message: message, onPreview: { previewImage = $0 })
                                .id(message.id)
                        }
                    } else if errorText == nil {
                        ProgressView().padding(.top, 40)
                    }
                    ForEach(pendingHere) { pending in
                        PendingRow(pending: pending) { Task { await model.discard(pending.id) } }.id(pending.id)
                    }
                    if let errorText {
                        Label(errorText, systemImage: "wifi.exclamationmark").font(.footnote).foregroundStyle(.secondary)
                            .padding()
                    }
                    if let conversation, conversation.status == .resolved, conversation.rating == nil {
                        RatingRow { rating in Task { await rate(rating) } }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: conversation?.messages.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: pendingHere.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .metriowlGroupedBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .navigationTitle(conversation?.subject ?? conversation?.category.title ?? tr("Conversation"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        // The parent keys this view by conversation ID. This task already
        // runs on first appearance, so a second initial fetch is unnecessary.
        .task(id: model.state?.unread) { await load(markRead: true, quiet: conversation != nil) }
        .sheet(item: $redacting) { image in
            RedactionEditor(imageData: image.data, redactions: image.redactions) { rects in
                if let index = images.firstIndex(where: { $0.id == image.id }) { images[index].redactions = rects }
                redacting = nil
            } onCancel: { redacting = nil }
        }
        .sheet(isPresented: Binding(get: { previewImage != nil }, set: { if !$0 { previewImage = nil } })) {
            if let previewImage {
                NavigationStack {
                    Image(decorative: previewImage, scale: 1).resizable().scaledToFit().padding()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { self.previewImage = nil } } }
                }
            }
        }
    }

    @ViewBuilder private var header: some View {
        if let state = model.state {
            VStack(spacing: 6) {
                if let expected = state.expectedResponseText, !expected.isEmpty {
                    Label(expected, systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
                }
                if let away = state.awayText, !away.isEmpty {
                    Label(away, systemImage: "moon.zzz").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.vertical, 4)
        }
    }

    private var inputBar: some View {
        VStack(spacing: 6) {
            if text.count > DraftLimits.body {
                Label(tr("The message can have at most 8000 characters."), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.red)
            }
            if !images.isEmpty || !selection.isEmpty {
                AttachmentStrip(images: $images, selection: $selection, errorText: $errorText, onRedact: { redacting = $0 })
                    .padding(.horizontal)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if images.isEmpty && selection.isEmpty {
                    PhotosPicker(selection: $selection, maxSelectionCount: DraftLimits.images, matching: .images) {
                        Image(systemName: "photo.badge.plus").font(.title3)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 6)
                    .accessibilityLabel(tr("Add picture"))
                }
                TextField(tr("Message"), text: $text, axis: .vertical)
                    .lineLimit(1 ... 5)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Palette.secondaryBackground, in: RoundedRectangle(cornerRadius: 18))
                Button {
                    Task { await send() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
                .disabled(!canSend)
                .accessibilityLabel(tr("Send"))
            }
            .padding(.horizontal)
        }
        .disabled(isSending)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canSend: Bool {
        !isSending && selection.isEmpty && text.count <= DraftLimits.body
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    private func load(markRead: Bool, quiet: Bool = false) async {
        do {
            let loaded = try await SupportCenter.shared.conversation(id: conversationID)
            guard !Task.isCancelled else { return }
            conversation = loaded
            errorText = nil
            if markRead, loaded.unread > 0 {
                await SupportCenter.shared.markRead(conversationID: conversationID)
                await model.refreshState(.chatOpen)
            }
        } catch let error as SupportError {
            if !Task.isCancelled, !quiet || conversation == nil { errorText = error.errorDescription }
        } catch {
            if !Task.isCancelled, !quiet || conversation == nil { errorText = error.localizedDescription }
        }
    }

    private func send() async {
        guard canSend else { return }
        isSending = true
        defer { isSending = false }
        let draft = MessageDraft(body: text, images: images.map(\.draft), diagnosticsConsent: false)
        do {
            _ = try await SupportCenter.shared.send(draft, in: conversationID)
            text = ""
            images = []
            errorText = nil
            await load(markRead: false, quiet: true)
        } catch let error as SupportError {
            errorText = error.errorDescription
        } catch {
            errorText = error.localizedDescription
        }
        await model.reloadPending()
    }

    private func rate(_ rating: ConversationRating) async {
        try? await SupportCenter.shared.rate(conversationID: conversationID, rating: rating)
        await load(markRead: false, quiet: true)
    }
}

private struct MessageRow: View {
    let message: Message
    let onPreview: (CGImage) -> Void

    var body: some View {
        let isUser = message.author == .user
        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
            if message.author == .team {
                Text(tr("Team")).font(.caption2).foregroundStyle(.secondary)
            } else if message.author == .system {
                Text(tr("Automatic reply")).font(.caption2).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                if !message.body.isEmpty {
                    Text(message.body).textSelection(.enabled)
                }
                ForEach(message.attachments) { attachment in
                    AttachmentImage(attachment: attachment, onTap: onPreview)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(isUser ? Color.white : Color.primary)
            .background(isUser ? Palette.userBubble : Palette.teamBubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(message.createdAt, format: .dateTime.day().month().hour().minute())
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct PendingRow: View {
    let pending: PendingMessage
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(pending.body.isEmpty ? tr("Picture") : pending.body)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(.white)
                .background(Palette.userBubble.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack(spacing: 6) {
                if let failure = pending.failureDetail {
                    Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    Button(tr("Delete"), role: .destructive, action: onDiscard)
                } else {
                    Label(tr("Waiting for a connection"), systemImage: "clock.arrow.circlepath").foregroundStyle(.secondary)
                    Button(tr("Delete"), role: .destructive, action: onDiscard)
                }
            }
            .font(.caption2)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct RatingRow: View {
    let onRate: (ConversationRating) -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(tr("Did this help?")).font(.subheadline)
            HStack(spacing: 12) {
                Button { onRate(.helpful) } label: { Label(tr("Yes"), systemImage: "hand.thumbsup") }
                Button { onRate(.notHelpful) } label: { Label(tr("No"), systemImage: "hand.thumbsdown") }
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Palette.secondaryBackground, in: RoundedRectangle(cornerRadius: 14))
    }
}

/// A picture of a message, loaded with the installation's credentials.
struct AttachmentImage: View {
    let attachment: Attachment
    let onTap: (CGImage) -> Void
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Button { onTap(image) } label: {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: 240, maxHeight: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Picture"))
            } else if failed {
                Label(tr("Picture"), systemImage: "photo").font(.footnote)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Palette.tertiaryBackground).frame(width: 160, height: 110).overlay(ProgressView())
            }
        }
        .task(id: attachment.id) {
            guard image == nil else { return }
            do {
                let data = try await SupportCenter.shared.attachmentData(for: attachment)
                image = uprightImage(from: data)
                failed = image == nil
            } catch {
                failed = true
            }
        }
    }
}
