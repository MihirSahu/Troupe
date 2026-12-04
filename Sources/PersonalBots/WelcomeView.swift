import SwiftUI

/// The real client (including automatic connection) starts only after the intro.
struct FirstLaunchView<Content: View>: View {
    @State private var progress: WelcomeProgress
    private let content: () -> Content

    init(directory: URL? = nil, @ViewBuilder content: @escaping () -> Content) {
        _progress = State(initialValue: WelcomeProgress(directory: directory))
        self.content = content
    }

    var body: some View {
        if progress.completed { content() }
        else { WelcomeView(finish: progress.finish) }
    }
}

struct WelcomeView: View {
    let finish: () throws -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var page = 0
    @State private var saveError = false
    @AccessibilityFocusState private var focusedHeading: Int?

    private static let slides: [(title: String, description: String, detail: String, symbol: String)] = [
        ("Your bots, together.",
         "A home for the bots on your own Hermes installation. Pick up your conversations on iPhone, iPad, and Mac.",
         "Your bots. Your server.", "bubble.left.and.bubble.right"),
        ("Bring your own Hermes",
         "You’ll need a running Hermes Bot Mode dashboard, its address, and your dashboard username and password.",
         "Open Connection to sign in. Troupe connects to your installation; it doesn’t host bots or include a model service.", "server.rack"),
        ("Pick a bot. Keep talking.",
         "Choose a bot to continue its conversation, send a message, or attach a photo or file. Open its details to explore its routines.",
         "Before connecting, review AI data sharing in Connection. Your Hermes server controls the model providers and integrations it uses.", "paperplane")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Troupe").font(.headline)
                Spacer()
                Text("\(page + 1) of \(Self.slides.count)")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                    .accessibilityLabel("Page \(page + 1) of \(Self.slides.count)")
                    .accessibilityIdentifier("welcome-page")
            }.padding(24)

            #if os(iOS)
            TabView(selection: $page) {
                ForEach(Self.slides.indices, id: \.self) { index in
                    slide(index).tag(index)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never))
            #else
            slide(page)
            #endif

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Palette.primary).background(Palette.canvas)
        .onChange(of: page) { _, index in focusedHeading = index }
        .alert("Couldn’t save your progress", isPresented: $saveError) {
            Button("OK", role: .cancel) { }
        } message: { Text("Troupe couldn’t remember that you finished the introduction. Try Get started again.") }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 560)
        #endif
    }

    private func slide(_ index: Int) -> some View {
        let slide = Self.slides[index]
        return ScrollView {
            VStack(spacing: 24) {
                if index == 0 {
                    Image("TroupeMark").resizable().scaledToFit()
                        .frame(maxWidth: textSize.isAccessibilitySize ? 160 : 240)
                        .clipShape(RoundedRectangle(cornerRadius: 40))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: slide.symbol)
                        .font(.system(size: textSize.isAccessibilitySize ? 52 : 76, weight: .light))
                        .foregroundStyle(Color(hex: index == 1 ? "#B498FF" : "#08D8C8"))
                        .frame(height: textSize.isAccessibilitySize ? 100 : 180)
                        .accessibilityHidden(true)
                }
                Text(slide.title).font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("welcome-heading-\(index)")
                    .accessibilityFocused($focusedHeading, equals: index)
                Text(slide.description).font(.title3)
                Text(slide.detail).font(.body).foregroundStyle(Palette.secondary)
                    .accessibilityIdentifier("welcome-detail-\(index)")
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 500)
            .padding(.horizontal, 28).padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }.accessibilityIdentifier("welcome-slide-\(index)")
    }

    private var footer: some View {
        VStack(spacing: 20) {
            HStack(spacing: 8) {
                ForEach(Self.slides.indices, id: \.self) { index in
                    Capsule().fill(index == page ? Palette.primary : Palette.outline)
                        .frame(width: index == page ? 20 : 7, height: 7)
                }
            }.accessibilityHidden(true)
            HStack(spacing: 16) {
                if page > 0 {
                    Button { move(to: page - 1) } label: {
                        Text("Back")
                            .frame(minWidth: 60, minHeight: 48)
                            .contentShape(Rectangle())
                    }.buttonStyle(BotPressStyle())
                        .accessibilityIdentifier("welcome-back")
                }
                Button {
                    if page < Self.slides.count - 1 { move(to: page + 1) }
                    else {
                        do { try finish() }
                        catch { saveError = true }
                    }
                } label: {
                    Text(page == Self.slides.count - 1 ? "Get started" : "Next")
                        .font(.headline).multilineTextAlignment(.center)
                        .padding(.horizontal, 20).padding(.vertical, 14)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(Color.black)
                        .background(Color(hex: "#08D8C8"), in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                }.buttonStyle(BotPressStyle())
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("welcome-next")
            }
        }.padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 24)
            .frame(maxWidth: 550).frame(maxWidth: .infinity)
    }

    private func move(to index: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { page = index }
    }
}
