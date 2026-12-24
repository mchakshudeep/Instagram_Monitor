import SwiftUI

struct LikedLogView: View {
    @Bindable var appState: AppState
    @State private var showLikedOnly = true
    @State private var selectedCategory: String = "All"
    @State private var searchText = ""

    private var filteredEvents: [ReelInteractionEvent] {
        appState.recentEvents.filter { event in
            if showLikedOnly && !event.isLiked { return false }
            if selectedCategory != "All" && event.inferredCategory != selectedCategory { return false }
            if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                let query = searchText.lowercased()
                let matchesHandle = event.displayHandle.lowercased().contains(query)
                let matchesCaption = event.captionSnippet.lowercased().contains(query)
                let matchesCategory = event.inferredCategory.lowercased().contains(query)
                return matchesHandle || matchesCaption || matchesCategory
            }
            return true
        }
    }

    private var availableCategories: [String] {
        let present = Set(appState.recentEvents.map(\.inferredCategory))
        return ["All"] + ContentCategorizer.allCategories.filter { present.contains($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Filter", selection: $showLikedOnly) {
                        Text("Liked Only").tag(true)
                        Text("All Scrolled").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)

                    if availableCategories.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(availableCategories, id: \.self) { category in
                                    Button {
                                        selectedCategory = category
                                    } label: {
                                        Text(category)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .foregroundStyle(selectedCategory == category ? .white : .primary)
                                            .background(
                                                Capsule().fill(
                                                    selectedCategory == category
                                                        ? Color.accentColor
                                                        : Color(.tertiarySystemFill)
                                                )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }

                if filteredEvents.isEmpty {
                    Section {
                        ContentUnavailableView(
                            showLikedOnly ? "No Liked Reels" : "No Reels Logged",
                            systemImage: showLikedOnly ? "heart.slash" : "film.stack",
                            description: Text("Reels captured during Live Tracking sessions from the past 7 days will appear here.")
                        )
                        .listRowBackground(Color.clear)
                    }
                } else {
                    Section("\(filteredEvents.count) item\(filteredEvents.count == 1 ? "" : "s")") {
                        ForEach(filteredEvents) { event in
                            ReelEventRow(
                                event: event,
                                onToggleLike: { appState.toggleLike(for: event) },
                                onSelectCategory: { appState.updateCategory(for: event, to: $0) }
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    appState.deleteEvent(event)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Content Log")
            .searchable(text: $searchText, prompt: "Search @handle or caption")
            .refreshable {
                appState.refreshAll()
            }
        }
    }
}

private struct ReelEventRow: View {
    let event: ReelInteractionEvent
    let onToggleLike: () -> Void
    let onSelectCategory: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(event.displayHandle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(event.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button(action: onToggleLike) {
                    Image(systemName: event.isLiked ? "heart.fill" : "heart")
                        .foregroundStyle(event.isLiked ? .red : .secondary)
                }
                .buttonStyle(.plain)
            }

            Text(event.captionSnippet)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(3)

            HStack {
                Menu {
                    ForEach(ContentCategorizer.allCategories, id: \.self) { category in
                        Button {
                            onSelectCategory(category)
                        } label: {
                            HStack {
                                Text(category)
                                if category == event.inferredCategory {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        CategoryBadge(category: event.inferredCategory)
                        Image(systemName: "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
        }
        .padding(.vertical, 4)
    }
}
