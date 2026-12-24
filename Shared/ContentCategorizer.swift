import Foundation

/// Lightweight, zero-ML-model on-device content classifier safe to run inside the
/// ~50 MB `BroadcastUploadExtension` memory limit.
public enum ContentCategorizer {
    public static let allCategories: [String] = [
        "Tech & AI",
        "Fitness",
        "Comedy & Memes",
        "News",
        "Finance",
        "Food & Travel",
        "Music",
        "Education",
        "Lifestyle",
        "Other"
    ]

    public static func symbolName(for category: String) -> String {
        switch category {
        case "Tech & AI": return "cpu.fill"
        case "Fitness": return "figure.run"
        case "Comedy & Memes": return "face.smiling.fill"
        case "News": return "newspaper.fill"
        case "Finance": return "chart.line.uptrend.xyaxis"
        case "Food & Travel": return "fork.knife"
        case "Music": return "music.note"
        case "Education": return "book.fill"
        case "Lifestyle": return "sparkles"
        default: return "tag.fill"
        }
    }

    private static let keywordWeights: [(category: String, keywords: [String], handleHints: [String])] = [
        (
            "Tech & AI",
            [
                "ai", "llm", "gpt", "claude", "gemini", "coding", "code", "developer", "dev",
                "programming", "swift", "swiftui", "ios", "xcode", "apple", "iphone", "android",
                "python", "javascript", "typescript", "react", "app", "software", "tech", "startup",
                "gadget", "hardware", "gpu", "robot", "automation", "machine learning", "neural",
                "linux", "github", "api", "cloud", "cybersecurity", "desk setup", "pc build"
            ],
            ["tech", "dev", "code", "ai", "swift", "ios", "apple", "nerd", "byte", "cyber"]
        ),
        (
            "Fitness",
            [
                "gym", "workout", "fitness", "lift", "lifting", "muscle", "protein", "cardio",
                "running", "run", "marathon", "yoga", "stretch", "mobility", "calisthenics",
                "dumbbell", "bench", "squat", "deadlift", "shoulder", "abs", "cut", "bulk",
                "training", "coach", "physique", "hiit", "creatine", "steps"
            ],
            ["fit", "gym", "lift", "gains", "run", "coach", "workout", "iron", "strength"]
        ),
        (
            "Comedy & Memes",
            [
                "meme", "memes", "funny", "lol", "lmao", "comedy", "skit", "joke", "prank",
                "pov", "relatable", "bro", "literally me", "laugh", "roast", "standup", "hilarious",
                "fails", "plot twist", "sarcasm", "when you", "nobody:"
            ],
            ["meme", "laugh", "comedy", "funny", "joke", "clips", "humor", "lol", "skit", "gag"]
        ),
        (
            "News",
            [
                "breaking", "news", "headline", "headlines", "report", "update", "politics",
                "election", "world", "government", "policy", "war", "summit", "press", "recap",
                "journalist", "global", "today in", "announcement"
            ],
            ["news", "daily", "times", "post", "press", "report", "headlines", "world"]
        ),
        (
            "Finance",
            [
                "stock", "stocks", "invest", "investing", "etf", "index fund", "crypto", "bitcoin",
                "money", "budget", "saving", "savings", "tax", "taxes", "wealth", "passive income",
                "finance", "financial", "dividend", "interest rate", "market", "portfolio", "roi",
                "real estate", "salary", "mortgage", "compound"
            ],
            ["finance", "money", "invest", "wealth", "market", "capital", "compound", "trade"]
        ),
        (
            "Food & Travel",
            [
                "recipe", "cook", "cooking", "chef", "food", "ramen", "pasta", "pizza", "coffee",
                "cafe", "espresso", "bake", "baking", "dessert", "restaurant", "street food",
                "travel", "trip", "flight", "hotel", "tokyo", "paris", "bali", "india", "europe",
                "itinerary", "hidden gem", "vlog", "foodie", "tasty"
            ],
            ["food", "eats", "cook", "chef", "kitchen", "bake", "travel", "trip", "roam", "coffee"]
        ),
        (
            "Music",
            [
                "song", "music", "guitar", "piano", "drums", "beat", "beats", "producer", "studio",
                "concert", "tour", "album", "vinyl", "lyrics", "cover", "vocals", "singing",
                "remix", "dj", "spotify", "playlist", "melody", "chord"
            ],
            ["music", "beats", "sound", "audio", "guitar", "piano", "records", "vibes", "dj"]
        ),
        (
            "Education",
            [
                "learn", "tutorial", "explained", "lesson", "history", "science", "physics",
                "math", "psychology", "fact", "facts", "did you know", "book", "books", "study",
                "tip", "tips", "how to", "guide", "course", "biology", "space", "nasa", "university"
            ],
            ["learn", "study", "edu", "science", "facts", "history", "math", "academy", "explain"]
        ),
        (
            "Lifestyle",
            [
                "morning routine", "aesthetic", "fashion", "outfit", "style", "skincare", "grooming",
                "minimalist", "minimal", "apartment", "home decor", "interior", "productivity",
                "habit", "habits", "journal", "mindset", "self care", "grwm", "ootd", "vlog"
            ],
            ["style", "life", "minimal", "home", "decor", "skin", "habit", "aesthetic", "daily"]
        )
    ]

    /// Classifies a Reel based on its caption snippet and creator `@handle`.
    public static func classify(caption: String, creatorHandle: String) -> String {
        let lowerCaption = caption.lowercased()
        let lowerHandle = creatorHandle.lowercased().replacingOccurrences(of: "@", with: "")

        let tokens = Set(
            lowerCaption
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )

        var bestCategory = "Other"
        var bestScore = 0

        for entry in keywordWeights {
            var score = 0
            for keyword in entry.keywords {
                if keyword.contains(" ") {
                    if lowerCaption.contains(keyword) {
                        score += 3
                    }
                } else if tokens.contains(keyword) || lowerCaption.contains("#\(keyword)") {
                    score += 2
                }
            }
            for hint in entry.handleHints {
                if lowerHandle.contains(hint) {
                    score += 2
                }
            }
            if score > bestScore {
                bestScore = score
                bestCategory = entry.category
            }
        }

        return bestScore > 0 ? bestCategory : "Other"
    }
}
