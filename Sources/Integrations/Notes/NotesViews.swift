import SwiftUI

/// `notes.text` — a note, with light Markdown.
struct NoteView: View {
    @Environment(\.tileAppearance) private var appearance
    private let config: WidgetConfig

    init(config: WidgetConfig) { self.config = config }

    private var text: String { config.string("text") }
    private var size: CGFloat { CGFloat(config.double("text_size") ?? 18) }
    private var alignment: TextAlignment {
        switch config.string("align") {
        case "center": return .center
        case "trailing": return .trailing
        default: return .leading
        }
    }
    private var frameAlignment: Alignment {
        switch config.string("align") {
        case "center": return .center
        case "trailing": return .bottomTrailing
        default: return .bottomLeading
        }
    }

    var body: some View {
        Group {
            if text.isEmpty {
                Text("Empty note. Add some text in this tile's settings.")
                    .font(appearance.font(13))
                    .foregroundStyle(.secondary)
            } else {
                Text(attributed)
                    .font(appearance.font(size))
                    .multilineTextAlignment(alignment)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
        .boardTile("Note")
    }

    /// Markdown if it parses, plain text if it does not.
    ///
    /// `AttributedString(markdown:)` throws on malformed input, and a board that showed an
    /// error because somebody typed a stray asterisk would be worse than one that shows the
    /// asterisk. `.inlineOnlyPreservingWhitespace` keeps line breaks, which the default
    /// option strips — and a note is mostly line breaks.
    private var attributed: AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(text)
    }
}

struct NoteConfigView: View {
    @Binding var config: WidgetConfig

    private var size: Double { config.double("text_size") ?? 18 }

    var body: some View {
        Form {
            Section {
                TextEditor(text: Binding(
                    get: { config.string("text") },
                    set: { config["text"] = $0 }
                ))
                .frame(minHeight: 140)
                .font(.system(size: 13, design: .monospaced))
            } header: {
                Text("Text")
            } footer: {
                Text("**bold**, *italic*, `code` and [links](https://example.com) work. Line breaks are kept as typed.")
            }

            Section("Layout") {
                Picker("Align", selection: Binding(
                    get: { config.string("align", default: "leading") },
                    set: { config["align"] = $0 }
                )) {
                    Text("Left").tag("leading")
                    Text("Center").tag("center")
                    Text("Right").tag("trailing")
                }
                LabeledContent("Size") {
                    HStack(spacing: 10) {
                        Slider(value: Binding(
                            get: { size },
                            set: { config["text_size"] = String(format: "%.0f", $0) }
                        ), in: 10...80, step: 1)
                        Text("\(Int(size))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 30, alignment: .trailing)
                    }
                }
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Text")
    }
}

// MARK: - Checklist

/// `notes.todo` — a checklist that can be ticked off on the board itself.
struct TodoView: View {
    @Environment(\.tileAppearance) private var appearance
    private let config: WidgetConfig

    init(config: WidgetConfig) { self.config = config }

    private var items: [TodoItem] { TodoItem.decode(config.string("items")) }
    private var hidesDone: Bool { (config.int("hide_done") ?? 0) != 0 }
    private var title: String { config.string("title", default: "List") }

    var body: some View {
        Group {
            if items.isEmpty {
                Text("Nothing on the list.")
                    .font(appearance.font(14))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(visible) { item in
                            row(item)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .boardTile(title)
    }

    private var visible: [TodoItem] {
        hidesDone ? items.filter { !$0.done } : items
    }

    private func row(_ item: TodoItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(item.done ? Color.accentColor : .secondary)
                .font(appearance.font(15))
            Text(item.text)
                .font(appearance.font(15))
                .strikethrough(item.done, color: .secondary)
                .foregroundStyle(item.done ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

struct TodoConfigView: View {
    @Binding var config: WidgetConfig
    @State private var draft = ""

    private var items: [TodoItem] {
        get { TodoItem.decode(config.string("items")) }
        nonmutating set { config["items"] = TodoItem.encode(newValue) }
    }

    var body: some View {
        Form {
            Section("List") {
                TextField("Title", text: Binding(
                    get: { config.string("title", default: "List") },
                    set: { config["title"] = $0 }
                ))
                Toggle("Hide ticked items", isOn: Binding(
                    get: { (config.int("hide_done") ?? 0) != 0 },
                    set: { config["hide_done"] = $0 ? "1" : "0" }
                ))
            }

            Section("Items") {
                ForEach(items) { item in
                    HStack {
                        Button {
                            toggle(item)
                        } label: {
                            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item.done ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)

                        TextField("Item", text: Binding(
                            get: { item.text },
                            set: { rename(item, to: $0) }
                        ))
                    }
                }
                .onDelete { offsets in
                    var current = items
                    current.remove(atOffsets: offsets)
                    items = current
                }
                .onMove { source, destination in
                    var current = items
                    current.move(fromOffsets: source, toOffset: destination)
                    items = current
                }

                HStack {
                    TextField("Add an item", text: $draft)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            TileAppearanceSection(config: $config)
        }
        .navigationTitle("Checklist")
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        items = items + [TodoItem(text: text)]
        draft = ""
    }

    private func toggle(_ item: TodoItem) {
        items = items.map {
            var copy = $0
            if copy.id == item.id { copy.done.toggle() }
            return copy
        }
    }

    private func rename(_ item: TodoItem, to text: String) {
        items = items.map {
            var copy = $0
            if copy.id == item.id { copy.text = text }
            return copy
        }
    }
}

struct NotesSettingsView: View {
    var body: some View {
        Form {
            Section {
                Text("Text and Checklist tiles keep their contents in the tile itself. Edit them with the Configure button in the layout editor.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Text & Lists")
            }
        }
        .navigationTitle("Text & Lists")
    }
}
