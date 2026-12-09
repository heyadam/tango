#if os(iOS)
import PaperLink
import PhotosUI
import SwiftUI
import UIKit

/// Designing from the phone (experimental): the chat with the assistant in tango on the
/// Mac, over the prototype it is changing. A sheet that stays low, so the prototype shows
/// above it and can still be touched.
struct DesignSheet: View {
    let design: PlayerDesign
    /// The live prototype's id, as the Mac sends it.
    let prototype: String
    let title: String
    @Environment(\.dismiss) private var dismiss

    private var chat: DesignChat? { design.chat(for: prototype) }

    var body: some View {
        NavigationStack {
            Group {
                if design.availability == .ready {
                    transcript
                } else {
                    ContentUnavailableView(
                        "Your Mac Is Not Answering", systemImage: "wifi.slash",
                        description: Text("Designing needs tango open on your Mac, with Play on iPhone and Design from iPhone turned on.")
                    )
                }
            }
            .safeAreaBar(edge: .bottom) {
                DesignComposer(
                    // Also while a question waits: the answer can be stopped then too, as on the Mac.
                    prompt: "Ask for a change", isWorking: chat?.isWorking == true,
                    isEnabled: design.availability == .ready,
                    send: { text, photo in design.send(text, picture: photo, to: prototype) },
                    stop: { design.stop(prototype) }
                )
            }
            .navigationTitle(title)
            .navigationSubtitle(modelTitle)
            .navigationBarTitleDisplayMode(.inline)
            // The Mac's models, under the title: the one chosen answers from then on.
            .toolbarTitleMenu {
                if let chat, let models = chat.models, models.count > 1 {
                    Picker("Model", selection: Binding(
                        get: { chat.model ?? "" },
                        set: { design.setModel($0, for: prototype) }
                    )) {
                        ForEach(Self.groups(of: models), id: \.name) { group in
                            Section(group.name) {
                                ForEach(group.models) { Text($0.title).tag($0.id) }
                            }
                        }
                    }
                    .disabled(chat.isWorking)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if chat?.undo != nil, chat?.isWorking == false {
                        Button("Undo", systemImage: "arrow.uturn.backward") { design.undo(prototype) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    /// The model answering, by name, under the prototype's.
    private var modelTitle: String {
        guard let chat, let id = chat.model else { return "" }
        return chat.models?.first { $0.id == id }?.title ?? ""
    }

    /// The models by whose they are, in the order the Mac lists them.
    static func groups(of models: [DesignChat.Model]) -> [(name: String, models: [DesignChat.Model])] {
        var groups: [(name: String, models: [DesignChat.Model])] = []
        for model in models {
            if let index = groups.firstIndex(where: { $0.name == model.group }) {
                groups[index].models.append(model)
            } else {
                groups.append((model.group, [model]))
            }
        }
        return groups
    }

    private var transcript: some View {
        let sending = design.sending(to: prototype)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let chat, !(chat.entries.isEmpty && chat.queued.isEmpty && sending.isEmpty) {
                        if chat.dropped > 0 {
                            Text("Earlier messages are in tango on your Mac.")
                                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                        }
                        ForEach(chat.entries) { entry in
                            DesignEntryRow(entry: entry)
                        }
                        ForEach(Array(chat.queued.enumerated()), id: \.offset) { _, text in
                            DesignBubble(text: text, note: "Waiting its turn")
                        }
                    } else if sending.isEmpty {
                        ContentUnavailableView(
                            "Ask for a Change", systemImage: "wand.and.stars",
                            description: Text("The assistant in tango on your Mac changes this prototype as you watch.")
                        )
                        .padding(.top, 24)
                    }
                    ForEach(Array(sending.enumerated()), id: \.offset) { _, text in
                        DesignBubble(text: text, note: "Sending…")
                    }
                    if let question = chat?.question {
                        DesignQuestionCard(question: question) { design.answer(prototype, $0) }
                            .id(question.id)
                    }
                    if let chat, chat.isWorking {
                        HStack(spacing: 8) {
                            if chat.question == nil { ProgressView() }
                            Text(chat.status.isEmpty ? "Working…" : chat.status).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if let problem = design.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Color.clear.frame(height: 1).id(Self.end)
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            // What is newest is what the person is watching.
            .onChange(of: chat) { proxy.scrollTo(Self.end, anchor: .bottom) }
            .onChange(of: sending) { proxy.scrollTo(Self.end, anchor: .bottom) }
        }
    }

    private static let end = "end"
}

/// One thing said or done in the chat.
private struct DesignEntryRow: View {
    let entry: DesignChat.Entry

    var body: some View {
        switch entry.kind {
        case .user:
            DesignBubble(text: entry.text, note: nil)
        case .assistant:
            Text(Self.marked(entry.text)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .thought:
            Text(entry.text).font(.footnote).italic().foregroundStyle(.secondary).lineLimit(3, reservesSpace: false)
        case .action:
            Label(entry.text, systemImage: entry.symbol ?? "wand.and.stars").font(.footnote).foregroundStyle(.secondary)
        case .problem:
            Label(entry.text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
        case .changes:
            Label(entry.text, systemImage: entry.symbol ?? "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
        case .question:
            Label(entry.text, systemImage: "questionmark.bubble").font(.footnote).foregroundStyle(.secondary)
        default:
            // A notice, or a kind a newer tango on the Mac has and this app does not.
            Text(entry.text).font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// The answer with its bold, italics, code and links, and its lines as they are.
    private static func marked(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// What the person said, on the right as in Messages.
private struct DesignBubble: View {
    let text: String
    /// Why it is not in the chat yet.
    let note: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(text)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .foregroundStyle(.white)
                .background(.tint, in: .rect(cornerRadius: 18))
                .opacity(note == nil ? 1 : 0.6)
            if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// What the assistant asks, with its choices. One question with one answer is answered by
/// a tap; more are chosen and then sent together. An answer in the person's own words is
/// typed below, as on the Mac.
private struct DesignQuestionCard: View {
    let question: DesignChat.Question
    let answer: ([String]) -> Void
    /// The choices taken, for each thing asked.
    @State private var picked: [Int: Set<String>] = [:]

    private var answersAtOnce: Bool { question.items.count == 1 && question.items[0].multiSelect == false }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(question.items.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 8) {
                    if !item.header.isEmpty {
                        Text(item.header).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(item.question).font(.headline)
                    ForEach(item.options, id: \.label) { option in
                        Button {
                            choose(option.label, of: index, in: item)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label)
                                    if !option.detail.isEmpty {
                                        Text(option.detail).font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if picked[index]?.contains(option.label) == true {
                                    Image(systemName: "checkmark").fontWeight(.semibold)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            if !answersAtOnce {
                Button("Answer") {
                    answer(question.items.indices.map { index in
                        // In the order they were offered, joined as the Mac joins them.
                        question.items[index].options.map(\.label).filter { picked[index]?.contains($0) == true }.joined(separator: "; ")
                    })
                }
                .buttonStyle(.borderedProminent)
                .disabled(picked.values.allSatisfy(\.isEmpty))
            }
        }
        .padding()
        .background(.fill.tertiary, in: .rect(cornerRadius: 16))
    }

    private func choose(_ label: String, of index: Int, in item: DesignChat.Question.Item) {
        if answersAtOnce { return answer([label]) }
        var taken = picked[index] ?? []
        if item.multiSelect {
            if taken.remove(label) == nil { taken.insert(label) }
        } else {
            taken = taken == [label] ? [] : [label]
        }
        picked[index] = taken
    }
}

/// Where a message is typed, a photo attached and the answer stopped.
struct DesignComposer: View {
    let prompt: String
    let isWorking: Bool
    let isEnabled: Bool
    /// Sends the text with the photo; whether it went.
    let send: (String, Data?) -> Bool
    let stop: () -> Void

    @State private var draft = ""
    /// The photo attached, as it is sent.
    @State private var photo: Data?
    @State private var picks = false
    @State private var picked: PhotosPickerItem?
    @State private var takes = false
    @State private var photoProblem = false
    /// Counts the photos chosen: one still being read is the last of them, and an earlier
    /// one that finishes late is not attached.
    @State private var photoLoads = 0
    @State private var isLoadingPhoto = false

    private var hasText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isLoadingPhoto {
                ProgressView().frame(width: 56, height: 56)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 10))
                    .padding(.leading, 44)
                    .accessibilityLabel("Reading the photo")
            } else if let photo, let image = UIImage(data: photo) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 56, height: 56).clipShape(.rect(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        Button("Remove Photo", systemImage: "xmark.circle.fill") { self.photo = nil }
                            .labelStyle(.iconOnly).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
                            .offset(x: 6, y: -6)
                    }
                    .padding(.leading, 44)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button("Choose Photo", systemImage: "photo.on.rectangle") { picks = true }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("Take Photo", systemImage: "camera") { takes = true }
                    }
                } label: {
                    Image(systemName: "plus").font(.title3).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Attach a Photo")
                TextField(prompt, text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
                if isWorking, !hasText {
                    Button("Stop", systemImage: "stop.fill", action: stop)
                        .labelStyle(.iconOnly).buttonStyle(.borderedProminent).buttonBorderShape(.circle)
                } else {
                    Button("Send", systemImage: "arrow.up") {
                        if send(draft, photo) {
                            draft = ""
                            photo = nil
                        }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderedProminent).buttonBorderShape(.circle)
                    // Not until a photo chosen is read: it would be sent without it, and
                    // the photo would go with the next message.
                    .disabled(!hasText || isLoadingPhoto)
                }
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .disabled(!isEnabled)
        .photosPicker(isPresented: $picks, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            photoLoads += 1
            let load = photoLoads
            isLoadingPhoto = true
            Task {
                // Made small here: the Mac is sent what the model will be, not the original.
                let made = (try? await item.loadTransferable(type: Data.self)).flatMap { PlayerDesign.picture(from: $0) }
                guard load == photoLoads else { return }
                isLoadingPhoto = false
                if let made { photo = made } else { photoProblem = true }
            }
        }
        .fullScreenCover(isPresented: $takes) {
            CameraPicker { image in
                takes = false
                guard let image else { return }
                if let made = image.jpegData(compressionQuality: 0.9).flatMap({ PlayerDesign.picture(from: $0) }) {
                    photo = made
                } else {
                    photoProblem = true
                }
            }
            .ignoresSafeArea()
        }
        .alert("That photo could not be used.", isPresented: $photoProblem) { Button("OK") {} }
        // `-designpicture test` attaches a picture drawn here: `simctl` can choose none. Not
        // when the launch also sends something, which then takes the picture with it.
        .task {
            let defaults = UserDefaults.standard
            guard defaults.string(forKey: "designpicture") == "test", defaults.string(forKey: "designsend") == nil,
                  defaults.string(forKey: "design") == nil, photo == nil else { return }
            photo = DesignTestCard.make()
        }
    }
}

/// The system's camera, for one photo.
private struct CameraPicker: UIViewControllerRepresentable {
    let taken: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(taken: taken) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let taken: (UIImage?) -> Void

        init(taken: @escaping (UIImage?) -> Void) { self.taken = taken }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            taken(info[.originalImage] as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            taken(nil)
        }
    }
}

/// Asks tango on the Mac for a new prototype, in words and perhaps with a photo. It
/// plays here as it is made.
struct NewPrototypeSheet: View {
    let design: PlayerDesign
    @Environment(\.dismiss) private var dismiss
    /// The model chosen here; nil until one is, and then the Mac's own choice answers.
    @State private var model: String?

    /// The one that will answer: chosen here, or the one the Mac starts new chats with.
    private var answering: String? { model ?? design.model }

    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "A New Prototype", systemImage: "wand.and.stars",
                description: Text("Say what to make. tango on your Mac makes it in a new document, and it plays here as it is built.")
            )
            .safeAreaBar(edge: .bottom) {
                if let problem = design.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                }
            }
            .safeAreaBar(edge: .bottom) {
                DesignComposer(
                    prompt: "Describe a prototype", isWorking: false, isEnabled: design.availability == .ready,
                    send: { text, photo in
                        // Gone before the prototype arrives: a cover asked for while a sheet
                        // is still up is dropped.
                        // The one shown, chosen or not: what the title says answers is what answers.
                        guard design.newPrototype(text, picture: photo, model: answering) else { return false }
                        dismiss()
                        return true
                    },
                    stop: {}
                )
            }
            .navigationTitle("New Prototype")
            .navigationSubtitle(design.models.first { $0.id == answering }?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            // The Mac's models, under the title, as in a prototype's chat.
            .toolbarTitleMenu {
                if design.models.count > 1 {
                    Picker("Model", selection: Binding(get: { answering ?? "" }, set: { model = $0 })) {
                        ForEach(DesignSheet.groups(of: design.models), id: \.name) { group in
                            Section(group.name) {
                                ForEach(group.models) { Text($0.title).tag($0.id) }
                            }
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

/// A picture to attach where none can be chosen: the simulator, driven by `simctl`.
enum DesignTestCard {
    static func make() -> Data? {
        let size = CGSize(width: 800, height: 600)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let text = NSAttributedString(string: "tango", attributes: [
                .font: UIFont.systemFont(ofSize: 160, weight: .bold), .foregroundColor: UIColor.white,
            ])
            let bounds = text.size()
            text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2))
        }
        return image.jpegData(compressionQuality: 0.9).flatMap { PlayerDesign.picture(from: $0) }
    }
}
#endif
