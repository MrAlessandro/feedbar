import WidgetKit

struct PlaceholderEntry: TimelineEntry {
    let date: Date
    let appGroupReady: Bool
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> PlaceholderEntry {
        PlaceholderEntry(date: .now, appGroupReady: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlaceholderEntry) -> Void) {
        completion(PlaceholderEntry(date: .now, appGroupReady: AppGroup.containerURL != nil))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlaceholderEntry>) -> Void) {
        let entry = PlaceholderEntry(date: .now, appGroupReady: AppGroup.containerURL != nil)
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}
