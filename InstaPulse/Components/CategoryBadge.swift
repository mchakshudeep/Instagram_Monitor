import SwiftUI

/// Consistent color mapping for inferred Reels content categories across badges and charts.
enum CategoryPalette {
    static func color(for category: String) -> Color {
        switch category {
        case "Tech & AI": return .blue
        case "Fitness": return .green
        case "Comedy & Memes": return .orange
        case "News": return .red
        case "Finance": return .teal
        case "Food & Travel": return .pink
        case "Music": return .purple
        case "Education": return .indigo
        case "Lifestyle": return .mint
        default: return .secondary
        }
    }
}

struct CategoryBadge: View {
    let category: String

    var body: some View {
        let color = CategoryPalette.color(for: category)
        HStack(spacing: 4) {
            Image(systemName: ContentCategorizer.symbolName(for: category))
                .font(.caption2)
            Text(category)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .foregroundStyle(color)
        .background(color.opacity(0.14), in: Capsule())
    }
}
