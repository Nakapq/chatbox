import ChatboxCore
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ThreadScreen: View {
    let state: AppState
    let conversation: Conversation

    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var pendingSend: (body: String, id: UUID)?
    @State private var sending = false
    @State private var syncing = false
    @State private var loadingEarlier = false
    @State private var latestSyncedID: Int?
    @State private var hasEarlier = false
    @State private var syncError: String?
    @State private var actionError: String?
    @State private var showingAttachmentSources = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var showingFilePicker = false
    @State private var showingCamera = false
    @State private var draftAttachment: AttachmentDraft?

    private var textToSend: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if hasEarlier {
                        Button("Earlier messages") { Task { await loadEarlier() } }
                            .frame(maxWidth: .infinity)
                            .disabled(loadingEarlier)
                    }
                    if messages.isEmpty && latestSyncedID != nil {
                        ContentUnavailableView("No messages", systemImage: "bubble.left",
                                               description: Text("Send the first message to start the conversation."))
                    }
                    if messages.isEmpty && latestSyncedID == nil && syncError == nil {
                        ProgressView("Loading messages").frame(maxWidth: .infinity)
                    }
                    ForEach(messages) { message in
                        MessageRow(state: state, message: message, own: message.authorId == state.session?.user.id)
                            .id(message.id)
                    }
                }
                .padding(16)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle(conversation.kind == .channel ? "# \(conversation.name)" : conversation.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await poll() }
        .chatAlert($actionError)
        .confirmationDialog("Add attachment", isPresented: $showingAttachmentSources, titleVisibility: .visible) {
            Button("Photo Library", systemImage: "photo.on.rectangle") { showingPhotoPicker = true }
            Button("Take Photo", systemImage: "camera") {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    showingCamera = true
                } else {
                    actionError = "The camera is unavailable on this device."
                }
            }
            Button("Browse Files", systemImage: "folder") { showingFilePicker = true }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhoto, matching: .images)
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task { await loadPhoto(item) }
        }
        .fileImporter(isPresented: $showingFilePicker, allowedContentTypes: [.image, .pdf]) { result in
            loadFile(result)
        }
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPicker { image in
                guard let data = image.jpegData(compressionQuality: 0.9) else {
                    actionError = "The captured photo could not be prepared."
                    return
                }
                prepareAttachment(data: data, name: "photo-\(Self.filenameDate).jpg", mediaType: "image/jpeg")
            }
            .ignoresSafeArea()
        }
        .sheet(item: $draftAttachment) { attachment in
            AttachmentReviewScreen(attachment: attachment) { caption in
                try await send(attachment: attachment, caption: caption)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let syncError { ErrorNotice(message: syncError) }
            HStack(alignment: .bottom, spacing: 10) {
                Button("Add attachment", systemImage: "plus") { showingAttachmentSources = true }
                    .labelStyle(.iconOnly)
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.12), in: Circle())
                    .disabled(sending)
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 14))
                Button(action: send) {
                    if sending {
                        ProgressView().frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 33))
                            .frame(width: 44, height: 44)
                    }
                }
                .accessibilityLabel("Send message")
                .disabled(sending || textToSend.isEmpty || textToSend.utf16.count > 2000)
            }
            if textToSend.utf16.count > 2000 {
                Text("Messages can contain up to 2,000 characters.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .background(.regularMaterial)
    }

    private func poll() async {
        while !Task.isCancelled {
            await syncMessages()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    private func syncMessages() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            var hasMore = false
            repeat {
                let previous = latestSyncedID
                let cursor = previous.map(MessageCursor.after)
                let page = try await state.request { service, token in
                    try await service.messages(conversationId: conversation.id, cursor: cursor, token: token)
                }
                guard !Task.isCancelled else { return }
                if previous == nil { hasEarlier = page.hasMore }
                merge(page.messages)
                latestSyncedID = page.messages.last?.id ?? previous ?? 0
                hasMore = previous != nil && page.hasMore
            } while hasMore && !Task.isCancelled
            syncError = nil
        } catch {
            if !Task.isCancelled { syncError = chatErrorText(error) }
        }
    }

    private func loadEarlier() async {
        guard let oldest = messages.first?.id, !loadingEarlier else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        do {
            let page = try await state.request { service, token in
                try await service.messages(conversationId: conversation.id, cursor: .before(oldest), token: token)
            }
            merge(page.messages)
            hasEarlier = page.hasMore
        } catch {
            actionError = chatErrorText(error)
        }
    }

    private func send() {
        let body = textToSend
        let sentDraft = draft
        let requestId = if let pendingSend, pendingSend.body == body { pendingSend.id } else { UUID() }
        pendingSend = (body, requestId)
        sending = true
        Task {
            defer { sending = false }
            do {
                let message = try await state.request { service, token in
                    try await service.sendMessage(body: body, attachmentIds: [], conversationId: conversation.id,
                                                  requestId: requestId, token: token)
                }
                pendingSend = nil
                if draft == sentDraft { draft = "" }
                merge([message])
                await syncMessages()
            } catch {
                actionError = chatErrorText(error)
            }
        }
    }

    private func merge(_ incoming: [ChatMessage]) {
        let seen = Set(messages.map(\.id))
        messages.append(contentsOf: incoming.filter { !seen.contains($0.id) })
        messages.sort { $0.id < $1.id }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhoto = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw ChatError(status: 0, message: "The selected photo could not be loaded.")
            }
            let type = AttachmentDraft.detectedImageType(data: data)
            guard let type else {
                throw ChatError(status: 0, message: "Choose a JPEG, PNG, HEIC, or HEIF image.")
            }
            prepareAttachment(data: data, name: "photo-\(Self.filenameDate).\(type.extensionName)",
                              mediaType: type.mediaType)
        } catch {
            actionError = chatErrorText(error)
        }
    }

    private func loadFile(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let values = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
            if let size = values.fileSize, size > AttachmentDraft.maximumBytes {
                throw ChatError(status: 413, message: "Attachments can be up to 10 MB.")
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let type = AttachmentDraft.allowedType(for: values.contentType, data: data) else {
                throw ChatError(status: 0, message: "Choose a JPEG, PNG, HEIC, HEIF, or PDF file.")
            }
            prepareAttachment(data: data, name: url.lastPathComponent, mediaType: type.mediaType)
        } catch {
            actionError = chatErrorText(error)
        }
    }

    private func prepareAttachment(data: Data, name: String, mediaType: String) {
        guard !data.isEmpty, data.count <= AttachmentDraft.maximumBytes else {
            actionError = "Attachments can be up to 10 MB."
            return
        }
        draftAttachment = AttachmentDraft(data: data, name: name, mediaType: mediaType)
    }

    private func send(attachment: AttachmentDraft, caption: String) async throws {
        let uploaded = try await state.request { service, token in
            try await service.uploadAttachment(data: attachment.data, name: attachment.name,
                                               mediaType: attachment.mediaType,
                                               conversationId: conversation.id, token: token)
        }
        let message = try await state.request { service, token in
            try await service.sendMessage(body: caption, attachmentIds: [uploaded.id],
                                          conversationId: conversation.id, requestId: UUID(), token: token)
        }
        merge([message])
        await syncMessages()
    }

    private static var filenameDate: String {
        String(Int(Date().timeIntervalSince1970))
    }
}

private struct MessageRow: View {
    let state: AppState
    let message: ChatMessage
    let own: Bool

    var body: some View {
        HStack {
            if own { Spacer(minLength: 28) }
            VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(own ? "You" : "@\(message.authorUsername)").fontWeight(.semibold)
                    if let date = message.sentDate { Text(date, style: .time) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(message.attachments) { attachment in
                    AttachmentCard(state: state, attachment: attachment, own: own)
                }
                if !message.body.isEmpty {
                    Text(message.body)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(own ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if !own { Spacer(minLength: 28) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AttachmentDraft: Identifiable {
    static let maximumBytes = 10 * 1024 * 1024

    let id = UUID()
    let data: Data
    let name: String
    let mediaType: String

    static func detectedImageType(data: Data) -> AttachmentType? {
        if data.starts(with: [0xff, 0xd8, 0xff]) { return .jpeg }
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return .png }
        guard data.count >= 12,
              String(data: data.subdata(in: 4..<8), encoding: .ascii) == "ftyp",
              let brand = String(data: data.subdata(in: 8..<12), encoding: .ascii) else { return nil }
        if ["heic", "heix", "hevc", "hevx"].contains(brand) { return .heic }
        if ["mif1", "msf1"].contains(brand) { return .heif }
        return nil
    }

    static func allowedType(for contentType: UTType?, data: Data) -> AttachmentType? {
        if data.starts(with: Data("%PDF-".utf8)), contentType?.conforms(to: .pdf) != false { return .pdf }
        return detectedImageType(data: data)
    }
}

private enum AttachmentType {
    case jpeg, png, heic, heif, pdf

    var mediaType: String {
        switch self {
        case .jpeg: "image/jpeg"
        case .png: "image/png"
        case .heic: "image/heic"
        case .heif: "image/heif"
        case .pdf: "application/pdf"
        }
    }

    var extensionName: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        case .heif: "heif"
        case .pdf: "pdf"
        }
    }
}

private struct AttachmentReviewScreen: View {
    let attachment: AttachmentDraft
    let send: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var caption = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    preview
                    HStack(spacing: 12) {
                        Image(systemName: attachment.mediaType == "application/pdf" ? "doc.fill" : "photo.fill")
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 40, height: 40)
                            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(attachment.name).fontWeight(.semibold).lineLimit(1)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.data.count), countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("MESSAGE").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        TextField("Optional caption", text: $caption, axis: .vertical)
                            .lineLimit(2...4)
                            .padding(12)
                            .background(Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                    if caption.utf16.count > 2000 {
                        Text("Messages can contain up to 2,000 characters.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let error { ErrorNotice(message: error) }
                    Button(action: sendAttachment) {
                        Group {
                            if sending { ProgressView().tint(.white) }
                            else { Text("Send file").fontWeight(.semibold) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(sending || caption.utf16.count > 2000)
                    Text("The file uploads before the message is posted.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Review attachment")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(sending)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(sending)
                }
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        if attachment.mediaType.hasPrefix("image/"), let image = UIImage(data: attachment.data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 360)
                .clipShape(RoundedRectangle(cornerRadius: 18))
        } else {
            VStack(spacing: 18) {
                Image(systemName: "doc.richtext.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(Color.accentColor)
                Text("PDF document").font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 260)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private func sendAttachment() {
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                try await send(caption.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
            } catch {
                self.error = chatErrorText(error)
            }
        }
    }
}

private struct AttachmentCard: View {
    let state: AppState
    let attachment: ChatAttachment
    let own: Bool

    @State private var data: Data?
    @State private var loading = false
    @State private var error: String?
    @State private var previewURL: URL?
    @State private var showingPreview = false

    var body: some View {
        Group {
            if attachment.mediaType.hasPrefix("image/") {
                imageContent
            } else {
                Button(action: openDocument) { fileContent }
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: 280)
        .padding(10)
        .background(own ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14))
        .task {
            if attachment.mediaType.hasPrefix("image/") { await loadData() }
        }
        .sheet(isPresented: $showingPreview) {
            if let previewURL { DocumentPreview(url: previewURL) }
        }
    }

    @ViewBuilder
    private var imageContent: some View {
        if let data, let image = UIImage(data: data) {
            VStack(alignment: .leading, spacing: 8) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                metadata
            }
        } else if let error {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ProgressView("Loading \(attachment.name)")
                .font(.caption)
                .frame(minWidth: 210, minHeight: 90)
        }
    }

    private var fileContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.fill")
                .foregroundStyle(Color.accentColor)
                .frame(width: 36, height: 36)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 9))
            metadata
            Spacer(minLength: 4)
            if loading { ProgressView() }
            else { Image(systemName: "arrow.down.circle").foregroundStyle(Color.accentColor) }
        }
        .frame(minWidth: 230)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(attachment.name).font(.caption.weight(.semibold)).lineLimit(1)
            Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteCount), countStyle: .file))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func loadData() async {
        guard data == nil, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            data = try await state.request { service, token in
                try await service.attachmentData(id: attachment.id, token: token)
            }
            error = nil
        } catch {
            self.error = "Attachment unavailable"
        }
    }

    private func openDocument() {
        guard !loading else { return }
        Task {
            await loadData()
            guard let data else { return }
            do {
                let safeName = URL(fileURLWithPath: attachment.name).lastPathComponent
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("\(attachment.id)-\(safeName)")
                try data.write(to: url, options: .atomic)
                previewURL = url
                showingPreview = true
            } catch {
                self.error = "The attachment could not be opened."
            }
        }
    }
}

private struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPicker
        init(parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onCapture(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

private struct DocumentPreview: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}
