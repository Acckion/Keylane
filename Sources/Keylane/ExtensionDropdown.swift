import KeylaneCore
import SwiftUI

extension MacOSReviewedViewSession.ListSnapshot.Dropdown {
    @MainActor func filterOptions(
        icon: (MacOSReviewedViewSession.Artwork) -> AnyView
    ) -> [ResultFilterOption] {
        sections.flatMap { section in
            section.options.map { option in
                ResultFilterOption(id: option.value, title: option.title, symbol: "line.3.horizontal.decrease",
                    customIcon: option.icon.map(icon),
                    keywords: (option.keywords ?? []) + (section.title.map { [$0] } ?? []),
                    sectionTitle: section.title)
            }
        }
    }
}
