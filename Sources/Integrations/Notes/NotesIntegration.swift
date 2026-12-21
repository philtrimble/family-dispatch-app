import Combine
import Foundation
import SwiftUI

/// One checklist item. Stored inside the tile's own config, so a list travels with the
/// layout rather than living in a separate store that could get out of step with it.
public struct TodoItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var done: Bool

    public init(id: String = UUID().uuidString, text: String, done: Bool = false) {
        self.id = id
        self.text = text
        self.done = done
    }

    /// Round-trips a list through the flat string map a `WidgetConfig` is.
    public static func decode(_ raw: String) -> [TodoItem] {
        guard let data = raw.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([TodoItem].self, from: data)) ?? []
    }

    public static func encode(_ items: [TodoItem]) -> String {
        guard let data = try? JSONEncoder().encode(items) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// Text and checklist tiles — DAKboard's "Text" and "Todo" blocks.
///
/// Both hold their content in the tile config rather than in an integration-wide store:
/// there is no service behind them, and two Text tiles are two independent notes. That also
/// means they survive the settings copy between Macs with the rest of the layout.
@MainActor
final class NotesIntegration: ObservableObject, Integration {
    let id = "notes"
    let displayName = "Text & Lists"

    private let settings: SettingsStore

    init(settings: SettingsStore) {
        self.settings = settings
    }

    var status: IntegrationStatus { .connected }
    func start() {}

    var descriptors: [WidgetDescriptor] {
        [
            WidgetDescriptor(kind: "notes.text",
                             displayName: "Text",
                             refreshPolicy: .never,
                             makeConfigView: { config in
                AnyView(NoteConfigView(config: config))
            }) { config in
                AnyView(NoteView(config: config))
            },
            WidgetDescriptor(kind: "notes.todo",
                             displayName: "Checklist",
                             refreshPolicy: .never,
                             makeConfigView: { config in
                AnyView(TodoConfigView(config: config))
            }) { config in
                AnyView(TodoView(config: config))
            },
        ]
    }

    func makeSettingsView() -> AnyView {
        AnyView(NotesSettingsView())
    }
}
