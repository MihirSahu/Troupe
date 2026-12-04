#if DEBUG
import SwiftUI
import BotsCore

/// A renderable composition of the real row/avatar/control components. Native
/// scroll/text-input surfaces are omitted because ImageRenderer cannot export
/// their AppKit backing views. This is a design fixture, not a simulator capture.
struct RosterFixtureRender: View {
    let bots: [Bot]
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                RoundControl(icon: "person.crop.circle", label: "Settings", action: {})
                Spacer(); Text("Preview").font(.caption).foregroundStyle(Palette.secondary)
            }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
            HStack(alignment: .top, spacing: 30) {
                ForEach(bots.filter(\.isPinned)) { bot in
                    PinnedBotLabel(bot: bot)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 20).padding(.vertical, 6)
            // A viewport supplies a bounded proposal without compressing the
            // content's natural height, just as the real ScrollView does.
            Color.clear.overlay(alignment: .top) {
                VStack(spacing: 0) {
                    ForEach(bots.filter { !$0.isPinned }) { bot in BotRow(bot: bot, unread: false) }
                }.padding(.horizontal, 20).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
            }.clipped()
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.title3)
                    Text("Search").font(.body)
                    Spacer()
                }.foregroundStyle(Palette.secondary).padding(.horizontal, 16).padding(.vertical, 2).frame(minHeight: 48)
                    .botControlSurface(in: Capsule())
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }.background(Palette.canvas)
    }
}
#endif
