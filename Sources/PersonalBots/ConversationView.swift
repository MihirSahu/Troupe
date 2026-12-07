import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import ImageIO
import BotsCore
#if os(macOS)
import AppKit
#endif

struct ConversationView: View {
    private static let contentWidth: CGFloat = 800
    @Bindable var model: AppModel
    @State private var modelPickerTarget: AttachmentTarget?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var bot: Bot
    var previewAttachmentMenu = false
    @State private var details = false
    @State private var importing = false
    @State private var answers: [PendingDecisionResponse: String] = [:]
    @State private var scrollState = ConversationScrollState()
    #if os(iOS)
    @State private var scrollMetrics = ConversationScrollMetrics()
    #else
    @State private var desktopTranscriptWidth: CGFloat?
    @State private var desktopTranscript = DesktopTranscriptMemory()
    @State private var thinkingOnScreen = true
    #endif
    @State private var isUserScrolling = false
    @State private var isScrollAnimating = false
    @FocusState private var composing: Bool
    @FocusState private var answering: PendingDecisionResponse?
    @State private var requestFocused = false
    @State private var composerFocusRequest = 0
    @State private var composerHitAreas: [Int: CGRect] = [:]
    @Namespace private var composerSpace
    @Namespace private var scrollViewport
    @State private var attachmentMenu = false
    @State private var menuAction: ComposerMenuAction?
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var attachmentTarget: AttachmentTarget?
    @State private var initialPositioned = false
    @State private var olderHistoryTask: Task<Void, Never>?
    @State private var deliveryRecovery: UnconfirmedSend?
    private var loadingPhoto: Bool { photo != nil }

    var body: some View {
        #if os(macOS)
        let visibleMessages = desktopTranscript.visibleMessages(from: model.messages, streaming: model.streamMessageID)
        #else
        let visibleMessages = model.messages.compactMap { $0.displayMessage(streaming: $0.id == model.streamMessageID) }
        #endif
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            if model.hasOlderHistory {
                                Button { loadEarlier(using: proxy) } label: {
                                    HStack(spacing: 8) {
                                        if model.loadingOlder { ProgressView().controlSize(.small) }
                                        Text(!model.connected ? "Connect to load earlier messages" : model.historyIssue ?? "Load earlier messages").font(.caption)
                                    }.frame(maxWidth: .infinity, minHeight: 28)
                                }.buttonStyle(.plain).foregroundStyle(Palette.secondary)
                                    .disabled(!model.conversationReady || model.loadingOlder)
                                    .accessibilityIdentifier("load-earlier-messages")
                            }
                            if visibleMessages.isEmpty && !model.loadingChat { ConversationIntro(bot: bot) }
                            ForEach(visibleMessages) { message in MessageBubble(message: message, streaming: message.id == model.streamMessageID) }
                            #if !os(macOS)
                            if model.working && !visibleMessages.contains(where: { $0.id == model.streamMessageID }) {
                                BotThinkingIndicator(bot: bot)
                            }
                            ForEach(model.decisions) { decision in
                                if decision.isSensitive {
                                    CredentialRequestView(model: model, decision: decision,
                                                          target: model.attachmentTarget(for: bot.id))
                                } else { decisionView(decision) }
                            }
                            #endif
                        }
                        #if os(macOS)
                        // Keep the continuously animated thinking row out of the
                        // lazy stack, so its frames do not re-place transcript rows.
                        // Request cards follow it here to keep their order.
                        let thinking = model.working && !visibleMessages.contains(where: { $0.id == model.streamMessageID })
                        if thinking || !model.decisions.isEmpty {
                            VStack(alignment: .leading, spacing: 22) {
                                if thinking {
                                    // This row is not lazy, so stop its motion off screen.
                                    BotThinkingIndicator(bot: bot, animating: thinkingOnScreen)
                                        .modifier(DesktopScrollVisibility(visible: $thinkingOnScreen))
                                        // A new row starts animating; scroll reports then pause it.
                                        .onAppear { thinkingOnScreen = true }
                                }
                                ForEach(model.decisions) { decision in
                                    if decision.isSensitive {
                                        CredentialRequestView(model: model, decision: decision,
                                                              target: model.attachmentTarget(for: bot.id))
                                    } else { decisionView(decision) }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            // Match the lazy stack's row spacing when it has rows.
                            .padding(.top, model.hasOlderHistory || !visibleMessages.isEmpty || !model.loadingChat ? 22 : 0)
                        }
                        #endif
                        // The target must exist even when the last message hasn't
                        // been realized by the lazy stack yet.
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(.horizontal, transcriptInset).padding(.top, transcriptTopInset).frame(maxWidth: Self.contentWidth).frame(maxWidth: .infinity)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: ConversationScrollMetricsKey.self, value: ConversationScrollMetrics(content: geometry.frame(in: .named(scrollViewport))))
                            }
                        }
                }
                .coordinateSpace(name: scrollViewport)
                // Lazy rows can revise their estimated height after a jump.
                // Keep actual content visible throughout that measurement.
                #if os(iOS)
                .defaultScrollAnchor(.bottom)
                #else
                .opacity(initialPositioned ? 1 : 0)
                .accessibilityHidden(!initialPositioned)
                #endif
                .overlay {
                    if !initialPositioned && model.loadingChat { ProgressView().accessibilityLabel("Loading recent messages") }
                }
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ConversationScrollMetricsKey.self, value: ConversationScrollMetrics(viewportHeight: geometry.size.height))
                    }
                }
                #if os(iOS)
                .scrollDismissesKeyboard(.immediately)
                #endif
                .modifier(TranscriptScrollInteraction(interacting: $isUserScrolling, animating: $isScrollAnimating))
                .accessibilityIdentifier("conversation-transcript")
                .overlay(alignment: .bottom) {
                    if scrollState.isAwayFromLatest {
                        HStack {
                            Spacer(minLength: 0)
                            Button {
                                scrollState.resumeFollowing()
                                isUserScrolling = false
                                scrollToLatest(using: proxy)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .frame(width: jumpButtonSize, height: jumpButtonSize)
                                    .contentShape(Circle())
                            }.buttonStyle(BotChromeButtonStyle())
                                .accessibilityLabel("Jump to latest message")
                                .accessibilityIdentifier("jump-to-latest")
                        }
                        .padding(.horizontal, transcriptInset)
                        .frame(maxWidth: Self.contentWidth)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity)
                    }
                }
                .onPreferenceChange(ConversationScrollMetricsKey.self) { metrics in
                    #if os(macOS)
                    // Observe the scroll position without asking AppKit to lay out
                    // the transcript again from inside this layout callback.
                    // The last geometry lives outside view state; re-render only
                    // when following or the jump button's visibility changes.
                    var next = scrollState
                    _ = next.update(metrics, previous: &desktopTranscript.previousMetrics,
                                    isInteracting: isUserScrolling, isAnimatingProgrammatically: isScrollAnimating)
                    if next != scrollState { scrollState = next }
                    if let width = metrics.content?.width, width.isFinite, width > 0,
                       desktopTranscriptWidth != width { desktopTranscriptWidth = width }
                    if !initialPositioned, let content = metrics.content, let height = metrics.viewportHeight,
                       height > 0, content.maxY <= height + 2 { initialPositioned = true }
                    #if DEBUG
                    MainThreadStallWatchdog.shared.recordScroll(ConversationStallSnapshot(
                        botID: bot.id, contentMinY: metrics.content.map { Double($0.minY) },
                        contentMaxY: metrics.content.map { Double($0.maxY) },
                        contentWidth: metrics.content.map { Double($0.width) },
                        viewportHeight: metrics.viewportHeight.map(Double.init),
                        followsLatest: next.followsLatest, isAwayFromLatest: next.isAwayFromLatest,
                        jumpRequested: next.jumpRequested, userScrolling: isUserScrolling,
                        scrollAnimating: isScrollAnimating, initialPositioned: initialPositioned,
                        working: model.working, sending: model.sending, loadingChat: model.loadingChat,
                        messages: model.messages.count, visibleMessages: visibleMessages.count,
                        decisions: model.decisions.count))
                    #endif
                    #else
                    scrollMetrics = metrics
                    let follow = scrollState.update(metrics, isInteracting: isUserScrolling,
                                                    isAnimatingProgrammatically: isScrollAnimating)
                    if !initialPositioned {
                        if !model.loadingChat || !visibleMessages.isEmpty {
                            scrollToLatest(using: proxy)
                            if let content = metrics.content, let height = metrics.viewportHeight,
                               height > 0, content.maxY <= height + 2 { initialPositioned = true }
                        }
                    } else if follow && !model.loadingChat { scrollToLatest(using: proxy) }
                    #endif
                    if initialPositioned, !scrollState.followsLatest,
                       let content = metrics.content, content.minY >= -2 {
                        loadEarlier(using: proxy)
                    }
                }
                #if os(macOS)
                .task(id: DesktopScrollRequest(messages: model.messages, width: desktopTranscriptWidth,
                                               working: model.working, sending: model.sending,
                                               loading: model.loadingChat, interacting: isUserScrolling)) {
                    await followDesktopTranscript(using: proxy, hasVisibleMessages: !visibleMessages.isEmpty)
                }
                #else
                .task(id: ScrollPositionRequest(metrics: scrollMetrics, initial: !initialPositioned,
                                                jump: scrollState.jumpRequested, loading: model.loadingChat, animating: isScrollAnimating)) {
                    guard !model.loadingChat, !isUserScrolling, !isScrollAnimating,
                          !initialPositioned || scrollState.jumpRequested else { return }
                    // A preference callback can run before ScrollViewReader has
                    // committed its targets. Retry after that layout completes.
                    await Task.yield()
                    guard !Task.isCancelled, model.selected?.id == bot.id,
                          !model.loadingChat, !isUserScrolling, !isScrollAnimating,
                          !initialPositioned || scrollState.jumpRequested else { return }
                    scrollToLatest(using: proxy)
                }
                #endif
                .onChange(of: isUserScrolling) { _, scrolling in
                    if scrolling { scrollState.cancelJump() }
                    #if os(iOS)
                    if scrolling { composing = false }
                    if !scrolling && scrollState.followsLatest && scrollState.isAwayFromLatest && !model.loadingChat {
                        scrollToLatest(using: proxy)
                    }
                    #endif
                }
                .onChange(of: model.loadingChat) { _, loading in
                    if loading && visibleMessages.isEmpty { initialPositioned = false }
                    #if os(iOS)
                    if !loading && !isUserScrolling && scrollState.followsLatest { scrollToLatest(using: proxy) }
                    #endif
                }
                .task(id: model.decisions.map(PendingDecisionResponse.init)) {
                    guard !model.decisions.isEmpty else { return }
                    // A new request can replace the previous card without
                    // changing the transcript height. Commit its lazy row,
                    // then bring it into view without reopening the chat.
                    await Task.yield()
                    guard !Task.isCancelled, model.selected?.id == bot.id,
                          !model.loadingChat, !isUserScrolling else { return }
                    scrollState.resumeFollowing()
                    scrollToLatest(using: proxy)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
                #if os(macOS)
                .frame(maxWidth: Self.contentWidth)
                .frame(maxWidth: .infinity)
                #endif
                .background { ChromeSurface() }
        }
        .foregroundStyle(Palette.primary).background(Palette.canvas)
        #if os(macOS)
        .toolbar { ToolbarItem(placement: .principal) { header } }
        #endif
        #if os(iOS)
        .navigationTitle(bot.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
        }
        #endif
        .sheet(isPresented: $details) { BotDetailsView(model: model, bot: bot) }
        .confirmationDialog("Allow new messages?", isPresented: Binding(
            get: { deliveryRecovery != nil }, set: { if !$0 { deliveryRecovery = nil } }
        ), titleVisibility: .visible, presenting: deliveryRecovery) { receipt in
            Button("Allow new messages") { model.allowNewMessages(after: receipt) }
                .accessibilityIdentifier("confirm-allow-new-messages")
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("The earlier message may already have arrived. It will not be resent. Your current draft will be kept.")
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images, preferredItemEncoding: .compatible)
        .task(id: photo) {
            guard let photo, let target = attachmentTarget else { return }
            defer { if self.photo == photo { self.photo = nil } }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self), !data.isEmpty, data.count <= 12 * 1024 * 1024 else { throw BotsError.invalidAttachment }
                guard !Task.isCancelled, model.isCurrent(target) else { return }
                // Inspect the transferred encoding; a compatible export may be
                // JPEG even when the original library asset was HEIC.
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let identifier = CGImageSourceGetType(source),
                      let type = UTType(identifier as String), type.conforms(to: .image),
                      let mime = type.preferredMIMEType else { throw BotsError.invalidAttachment }
                await model.addAttachment(data, name: "Photo.\(type.preferredFilenameExtension ?? "jpg")", mime: mime, target: target)
            } catch { if !Task.isCancelled, model.isCurrent(target) { model.notice = error.localizedDescription } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            guard let target = attachmentTarget, model.isCurrent(target) else { return }
            switch result { case .success(let files): if let url = files.first { Task { await model.addFile(url, target: target) } }; case .failure(let error): model.notice = error.localizedDescription }
        }
        .onChange(of: model.draft) { _, _ in model.saveDraft() }
        .task(id: RecoveryRequest(connection: model.connectionID, needed: recoveryNeeded)) {
            let connection = model.connectionID
            // Recover read-only snapshots, never replay a message or approval.
            // Cancellation and identity checks keep this scoped to the open chat.
            while recoveryNeeded && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                guard !Task.isCancelled, recoveryNeeded, model.connectionID == connection,
                      model.selected?.id == bot.id else { return }
                if model.loadingChat || model.sending { continue }
                await model.refreshConversation(createIfMissing: false)
            }
        }
        .onAppear {
            model.conversationAppeared(bot)
            if previewAttachmentMenu && model.demo { attachmentMenu = true }
        }
        .onPreferenceChange(ConversationRequestFocusKey.self) { requestFocused = $0 }
        .onDisappear {
            model.conversationDisappeared(bot)
            composing = false
            answering = nil
            requestFocused = false
            attachmentMenu = false
            menuAction = nil
            olderHistoryTask?.cancel(); olderHistoryTask = nil
            model.saveDraft()
        }
        #if os(iOS)
        // A NavigationStack can retain the previous destination's keyboard
        // inset during a back swipe. Inline questions and credentials own
        // this chat's keyboard too, even when the composer isn't focused.
        .ignoresSafeArea(editingConversation ? [] : .keyboard, edges: .bottom)
        #endif
        #if os(macOS)
        .task(id: bot.id) {
            await Task.yield()
            guard !Task.isCancelled, model.selected?.id == bot.id else { return }
            composerFocusRequest &+= 1
        }
        #endif
    }
    #if os(macOS)
    private func followDesktopTranscript(using proxy: ScrollViewProxy, hasVisibleMessages: Bool) async {
        // A new message and the composer clearing can resize the transcript in
        // separate passes. Follow these changes once and allow one correction
        // after the lazy stack measures the destination.
        await Task.yield()
        guard canFollowDesktopTranscript(hasVisibleMessages: hasVisibleMessages) else { return }
        scrollToLatest(using: proxy)
        do { try await Task.sleep(for: .milliseconds(16)) }
        catch { return }
        guard canFollowDesktopTranscript(hasVisibleMessages: hasVisibleMessages) else { return }
        if scrollState.isAwayFromLatest { scrollToLatest(using: proxy) }
        if !initialPositioned { initialPositioned = true }
    }

    private func canFollowDesktopTranscript(hasVisibleMessages: Bool) -> Bool {
        !Task.isCancelled && model.selected?.id == bot.id && !isUserScrolling && !isScrollAnimating
            && (!initialPositioned || scrollState.followsLatest)
            && (!model.loadingChat || (!initialPositioned && hasVisibleMessages))
    }
    #endif

    private func scrollToLatest(using proxy: ScrollViewProxy) {
        // Layout retries must preserve the explicit button's animation rather
        // than replacing it with an immediate jump as lazy rows are measured.
        let animation: Animation? = scrollState.jumpRequested && !reduceMotion ? .smooth(duration: 0.35) : nil
        withAnimation(animation) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func loadEarlier(using proxy: ScrollViewProxy) {
        guard olderHistoryTask == nil, model.hasOlderHistory, !model.loadingOlder, !model.loadingChat else { return }
        scrollState.pauseFollowing()
        olderHistoryTask = Task { @MainActor in
            defer { olderHistoryTask = nil }
            let anchor = await model.loadOlderHistory()
            guard !Task.isCancelled, model.selected?.id == bot.id else { return }
            if let anchor { proxy.scrollTo(anchor, anchor: .top) }
        }
    }
    private var transcriptInset: CGFloat {
        #if os(macOS)
        16
        #else
        20
        #endif
    }
    private var transcriptTopInset: CGFloat {
        20
    }
    private var composerControlSize: CGFloat {
        #if os(macOS)
        32
        #else
        44
        #endif
    }
    private var jumpButtonSize: CGFloat {
        #if os(macOS)
        32
        #else
        46
        #endif
    }
    private var sendIconSize: CGFloat {
        #if os(macOS)
        28
        #else
        34
        #endif
    }
    private var composerOuterInset: CGFloat {
        #if os(macOS)
        10
        #else
        12
        #endif
    }
    private var composerBottomInset: CGFloat {
        #if os(macOS)
        composerOuterInset
        #else
        InputBarLayout.bottomPadding(isFocused: editingConversation)
        #endif
    }
    private var editingConversation: Bool { composing || answering != nil || requestFocused }
    private var header: some View {
        Button { details = true } label: {
            HStack(spacing: 10) {
                BotFace(color: bot.color, shape: bot.shape, size: headerFaceSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bot.name).font(.headline).lineLimit(1)
                    #if os(iOS)
                    Text(connectionLabel).font(.caption).foregroundStyle(Palette.secondary)
                    #endif
                }
            }
            #if os(macOS)
            .padding(.horizontal, 8).frame(minHeight: 32)
            #else
            .frame(minHeight: 44)
            #endif
        }.buttonStyle(BotPressStyle()).accessibilityLabel("\(bot.name), bot details and routines")
            .accessibilityIdentifier("bot-details")
            #if os(macOS)
            .help(connectionLabel)
            .accessibilityValue(connectionLabel)
            #endif
    }
    private var connectionLabel: String {
        model.connecting ? "Connecting…" : model.connected ? (model.working ? "Working…" : "Your ongoing conversation") : model.demo ? "Local preview" : "Offline"
    }
    private var headerFaceSize: CGFloat {
        #if os(macOS)
        24
        #else
        32
        #endif
    }
    private func decisionView(_ decision: Decision) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(decision.kind.contains("approval") ? "Needs your approval" : "A question for you", systemImage: "hand.raised")
                .font(.headline)
            Text(decision.prompt).textSelection(.enabled)
            if decision.kind.contains("approval") {
                HStack {
                    Button("Allow once") { Task { await model.decide(decision, answer: "once") } }.buttonStyle(.borderedProminent).tint(.blue).disabled(!decision.allowedChoices.contains("once"))
                    Button("Deny") { Task { await model.decide(decision, answer: "deny") } }.buttonStyle(.bordered).disabled(!decision.allowedChoices.contains("deny"))
                }
            } else if !decision.choices.isEmpty {
                ClarificationChoiceView(model: model, decision: decision,
                                        target: model.attachmentTarget(for: bot.id))
                    .id(PendingDecisionResponse(decision))
            } else {
                TextField("Your answer", text: Binding(get: { answers[PendingDecisionResponse(decision)] ?? "" }, set: { answers[PendingDecisionResponse(decision)] = $0 })).textFieldStyle(.roundedBorder)
                    .focused($answering, equals: PendingDecisionResponse(decision))
                Button("Answer") { let text = answers[PendingDecisionResponse(decision)] ?? ""; Task { await model.decide(decision, answer: text) } }.disabled((answers[PendingDecisionResponse(decision)] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if model.deciding.contains(decision.id) { ProgressView() }
            if model.uncertainDecisions.contains(decision.id) { Text("Checking outcome with Hermes. This decision will not be sent again automatically.").font(.caption).foregroundStyle(.orange) }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Palette.outline))
            .disabled(!model.connected || model.deciding.contains(decision.id) || model.uncertainDecisions.contains(decision.id))
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.modelSelectionNeedsRefresh {
                Text("Refresh the model picker to verify your conversation model before sending.").font(.caption).foregroundStyle(Palette.secondary)
            }
            if let status = model.connectionStatus ?? model.conversationIssue {
                Text(status).font(.caption).foregroundStyle(Palette.secondary)
                    .accessibilityIdentifier("conversation-sync-status")
            }
            if let receipt = model.unconfirmedSend {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Checking delivery with Hermes before sending again. Your draft is retained.")
                        .foregroundStyle(.orange)
                    Text(receipt.previewText)
                        .lineLimit(3).textSelection(.enabled)
                        .accessibilityIdentifier("unconfirmed-message")
                    if let route = receipt.submission.modelOverride {
                        Text("Requested model: \(route.model) · \(route.provider)").lineLimit(2)
                    }
                    HStack(spacing: 16) {
                        Button("Check again") {
                            Task {
                                guard model.unconfirmedSend == receipt else { return }
                                await model.refreshConversation(createIfMissing: false)
                            }
                        }.disabled(!model.connected || model.loadingChat || model.sending)
                        Button("Allow new messages") { deliveryRecovery = receipt }
                            .accessibilityIdentifier("allow-new-messages")
                            .disabled(model.loadingChat || model.sending)
                    }.buttonStyle(.borderless)
                }.font(.caption)
            }
            if !model.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.attachments) { attachment in
                            HStack(spacing: 4) {
                                if let preview = attachment.preview {
                                    Image(preview, scale: 1, label: Text("Preview of \(attachment.name)"))
                                        .resizable().scaledToFill().frame(width: 56, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                Label(attachment.name, systemImage: "paperclip").font(.callout).lineLimit(1)
                                    .truncationMode(.middle).frame(maxWidth: 240)
                                Button { model.removeAttachment(attachment.id) } label: { Image(systemName: "xmark.circle.fill").frame(width: composerControlSize, height: composerControlSize) }
                                    .accessibilityLabel("Remove \(attachment.name) from message").disabled(model.sending)
                            }.padding(.leading, 8).padding(.vertical, attachment.preview == nil ? 0 : 6)
                                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
                                #if os(macOS)
                                .help(attachment.name)
                                #endif
                        }
                    }.foregroundStyle(Palette.secondary).buttonStyle(BotPressStyle())
                }
            }
            if model.attaching || loadingPhoto { HStack { ProgressView().controlSize(.small); Text("Adding attachment…").font(.caption).foregroundStyle(Palette.secondary) } }
            ComposerLayout(expanded: composerExpanded) {
                Button { attachmentTarget = model.attachmentTarget(for: bot.id); attachmentMenu = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: sendIconSize * 0.6)).foregroundStyle(Palette.secondary)
                        .frame(width: sendIconSize, height: sendIconSize)
                        .background(Palette.outline, in: Circle())
                        .frame(width: composerControlSize, height: composerControlSize)
                        .contentShape(Rectangle())
                }.disabled(!model.conversationReady || model.attaching || loadingPhoto || model.sending)
                    .accessibilityLabel("Attachments and model")
                    .background { composerHitArea(0) }
                    .popover(isPresented: $attachmentMenu, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                        composerMenu
                            .presentationCompactAdaptation(.popover)
                            .onDisappear { performMenuAction() }
                    }
                #if os(macOS)
                DesktopComposer(text: $model.draft, placeholder: "Ask \(bot.name)", focusRequest: composerFocusRequest,
                                submit: submitMessage)
                    .background { composerHitArea(1) }
                #else
                // Keep one editor in the hierarchy as line breaks change the
                // layout, preserving selection, dictation and focus.
                TextField("Ask \(bot.name)", text: $model.draft, axis: .vertical)
                    .lineLimit(1...7).textFieldStyle(.plain)
                    .tint(.blue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: composerControlSize)
                    .contentShape(Rectangle())
                    .focused($composing).accessibilityIdentifier("chat-composer")
                    // The plain editor's blank area must focus too, especially
                    // on iPad where it is much wider than the placeholder.
                    .simultaneousGesture(TapGesture().onEnded { composing = true })
                #endif
                HStack(spacing: 8) {
                    if model.working {
                        Button { Task { await model.stop() } } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: sendIconSize * 0.45))
                                .frame(width: sendIconSize, height: sendIconSize)
                                .background(Palette.outline, in: Circle())
                                .frame(width: composerControlSize, height: composerControlSize)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("Stop bot").disabled(!model.conversationReady)
                            .background { composerHitArea(2) }
                    }
                    Button { submitMessage() } label: {
                        Image(systemName: model.working ? "text.badge.plus" : "arrow.up")
                            .font(.system(size: sendIconSize * 0.6, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: sendIconSize, height: sendIconSize)
                            .background(Palette.sendAction, in: Circle())
                            .frame(width: composerControlSize, height: composerControlSize)
                            .contentShape(Rectangle())
                            .opacity(canSend ? 1 : 0.35)
                    }.disabled(!canSend)
                        .accessibilityIdentifier("send-message")
                        .accessibilityLabel(model.working ? "Queue message" : "Send message")
                        .keyboardShortcut(.return, modifiers: .command)
                        .background { composerHitArea(3) }
                }
            }.buttonStyle(BotPressStyle())
                #if os(macOS)
                .padding(8)
                #else
                .padding(.horizontal, composerExpanded ? 8 : 4)
                .padding(.vertical, composerExpanded ? 8 : 2)
                #endif
                .botControlSurface(in: RoundedRectangle(cornerRadius: 28))
                #if os(iOS)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("message-input-bar")
                #endif
                #if os(macOS)
                .coordinateSpace(name: composerSpace)
                .contentShape(RoundedRectangle(cornerRadius: 28))
                .onPreferenceChange(ComposerHitAreasKey.self) { composerHitAreas = $0 }
                .simultaneousGesture(SpatialTapGesture().onEnded { event in
                    // Observe the whole surface, including its glass layer,
                    // while leaving editor placement and control clicks alone.
                    guard !composerHitAreas.isEmpty,
                          !composerHitAreas.values.contains(where: { $0.contains(event.location) }) else { return }
                    composerFocusRequest &+= 1
                })
                #endif
        }.padding(.horizontal, transcriptInset).padding(.top, composerOuterInset).padding(.bottom, composerBottomInset)
            .sheet(item: $modelPickerTarget) { target in ModelPickerView(model: model, target: target) }
    }
    private enum ComposerMenuAction { case photo, file, model }

    private func chooseMenuAction(_ action: ComposerMenuAction) {
        menuAction = action
        attachmentMenu = false
    }

    private func performMenuAction() {
        guard let action = menuAction else { return }
        menuAction = nil
        guard let target = attachmentTarget, model.isCurrent(target) else { return }
        // Wait for the popover to leave the presentation hierarchy before a
        // system picker or model sheet takes ownership of it.
        switch action {
        case .photo: choosingPhoto = true
        case .file: importing = true
        case .model: modelPickerTarget = target
        }
    }

    private var composerMenu: some View {
        ViewThatFits(in: .vertical) {
            composerMenuRows.fixedSize(horizontal: false, vertical: true)
            ScrollView { composerMenuRows }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 360)
        }
        .frame(width: 260)
        .buttonStyle(BotPressStyle())
        .foregroundStyle(Palette.primary).background(Palette.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer-menu")
    }
    private var composerMenuRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { chooseMenuAction(.photo) } label: {
                Label("Photo library", systemImage: "photo")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("Photo library")
            Button { chooseMenuAction(.file) } label: {
                Label("Choose file", systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityIdentifier("Choose file")
            Divider()
            Button { chooseMenuAction(.model) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Model", systemImage: "slider.horizontal.3")
                    #if os(macOS)
                    Text(model.selectedModel.map { $0.model + " · " + $0.provider } ?? "Bot default")
                        .font(.caption).foregroundStyle(Palette.secondary)
                    #else
                    Text(model.selectedModel?.model ?? "Bot default")
                        .font(.caption).foregroundStyle(Palette.secondary)
                    #endif
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .disabled(modelSelectionDisabled)
            .accessibilityLabel(modelSelectionLabel)
            .accessibilityValue(modelSelectionValue)
            .accessibilityIdentifier("conversation-model")
        }.padding(12)
    }
    private var modelSelectionDisabled: Bool {
        !model.conversationReady || model.demo || model.sending || model.changingModel || model.unconfirmedSend != nil
    }
    private var modelSelectionLabel: String {
        "Conversation model: \(model.selectedModel.map { $0.model + " through " + $0.provider } ?? "Bot default")"
    }
    private var modelSelectionValue: String {
        model.modelSelectionNeedsRefresh ? "Refresh required" : (model.selectedModel == nil ? "" : "Saved for this conversation")
    }
    @ViewBuilder private func composerHitArea(_ index: Int) -> some View {
        #if os(macOS)
        GeometryReader { geometry in
            Color.clear.preference(key: ComposerHitAreasKey.self,
                                   value: [index: geometry.frame(in: .named(composerSpace))])
        }.allowsHitTesting(false)
        #endif
    }
    private var canSend: Bool {
        model.conversationReady && !model.sending && !model.changingModel && !model.modelSelectionNeedsRefresh && !model.attaching && !loadingPhoto && !model.uncertainBots.contains(bot.id) && (!model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.attachments.isEmpty)
    }
    private var composerExpanded: Bool {
        #if os(macOS)
        // Moving a focused AppKit editor after its first character triggers
        // native scroll-to-visible behavior. Let it grow in the same row.
        false
        #else
        model.draft.contains(where: \.isNewline)
        #endif
    }
    private func submitMessage() {
        guard canSend else { return }
        Task { await model.send() }
    }
    private var recoveryNeeded: Bool {
        scenePhase == .active && model.selected?.id == bot.id && model.conversationRecoveryNeeded
    }
    private struct RecoveryRequest: Equatable {
        let connection: UUID
        let needed: Bool
    }
    #if os(macOS)
    private struct DesktopScrollRequest: Equatable {
        let messages: [ChatMessage]
        let width: CGFloat?
        let working: Bool
        let sending: Bool
        let loading: Bool
        let interacting: Bool
    }
    #else
    private struct ScrollPositionRequest: Equatable {
        let metrics: ConversationScrollMetrics
        let initial: Bool
        let jump: Bool
        let loading: Bool
        let animating: Bool
    }
    #endif
}

/// Inline request cards report focus without exposing their entered text.
struct ConversationRequestFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}

/// Credential text lives only in this card's transient state. Ordinary question
/// answers and chat drafts never receive it.
struct CredentialRequestView: View {
    @Bindable var model: AppModel
    let decision: Decision
    let target: AttachmentTarget?
    @Environment(\.scenePhase) private var scenePhase
    @State private var value = ""
    @State private var revealed = false
    @FocusState private var focused: Bool

    private var available: Bool {
        scenePhase == .active && model.conversationReady && target.map(model.isCurrent) == true
            && model.decisions.contains(decision)
            && !model.deciding.contains(decision.id) && !model.uncertainDecisions.contains(decision.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(decision.kind == "sudo" ? "Sudo password requested" : "Credential requested", systemImage: "lock")
                .font(.headline)
            if let name = decision.credentialName, !name.isEmpty { Text(name).font(.subheadline.monospaced()) }
            Text(decision.prompt).textSelection(.enabled)
            Text("Server: \(model.profile.url)").font(.caption).foregroundStyle(Palette.secondary)
            HStack(spacing: 8) {
                Group {
                    if revealed { TextField(inputLabel, text: $value) }
                    else { SecureField(inputLabel, text: $value) }
                }
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .privacySensitive()
                    .accessibilityIdentifier("credential-input")
                    .disabled(!available)
                    .onSubmit { if available && !value.isEmpty { respond(value) } }
                Button {
                    revealed.toggle()
                    focused = true
                } label: {
                    Image(systemName: revealed ? "eye.slash" : "eye")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain).foregroundStyle(Palette.primary)
                    .accessibilityLabel(revealed ? "Hide input" : "Show input")
                    .accessibilityIdentifier("credential-visibility")
                    .disabled(!available)
            }
            ViewThatFits(in: .horizontal) {
                HStack { responseButtons }
                VStack(alignment: .leading) { responseButtons }
            }
            Text(decision.isBrowserInput
                 ? "Used only for this browser session. Troupe does not save this value."
                 : decision.kind == "sudo"
                 ? "Sent directly to Hermes for sudo. Troupe does not save this password."
                 : "Sent directly to Hermes for credential storage. Troupe does not save this value.")
                .font(.caption).foregroundStyle(Palette.secondary)
            if model.deciding.contains(decision.id) { ProgressView().accessibilityLabel("Sending credential response") }
            if model.uncertainDecisions.contains(decision.id) {
                Text("Checking the response with Hermes. It will not be sent again automatically.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Palette.outline))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("credential-request")
        .preference(key: ConversationRequestFocusKey.self, value: focused)
        .onChange(of: available) { _, ready in if !ready { clear() } }
        .onChange(of: decision) { _, _ in clear() }
        .onChange(of: target) { _, _ in clear() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { clear() } }
        .onDisappear { clear() }
    }

    @ViewBuilder private var responseButtons: some View {
        Button("Submit") { respond(value) }
            .buttonStyle(.borderedProminent).tint(Palette.sendAction)
            .disabled(!available || value.isEmpty)
            .accessibilityIdentifier("credential-submit")
        Button("Cancel", role: .cancel) { respond("") }
            .buttonStyle(.bordered).disabled(!available)
            .accessibilityIdentifier("credential-cancel")
    }

    private var inputLabel: String { decision.kind == "sudo" ? "Sudo password" : "Credential" }
    private func clear() { value = ""; revealed = false; focused = false }
    private func respond(_ response: String) {
        guard available, let target else { return }
        clear()
        Task { await model.answerCredential(decision, value: response, target: target) }
    }
}

/// Keep the same editor in place. On Mac, buttons anchor to the last line of
/// multiline input. On iOS, explicit line breaks move controls below the editor;
/// single-line drafts keep the compact row and wrapped text grows naturally.
private struct ComposerLayout: Layout {
    var expanded: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = measure(proposal, subviews: subviews)
        return CGSize(width: sizes.width, height: sizes.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = measure(ProposedViewSize(width: bounds.width, height: nil), subviews: subviews)
        #if os(macOS)
        let controlsY = bounds.maxY - sizes.controlsHeight
        #else
        let controlsY = expanded ? bounds.maxY - sizes.controlsHeight : bounds.minY + (sizes.height - sizes.controlsHeight) / 2
        #endif
        subviews[0].place(at: CGPoint(x: bounds.minX, y: controlsY + (sizes.controlsHeight - sizes.leading.height) / 2),
                          anchor: .topLeading, proposal: ProposedViewSize(sizes.leading))
        let editorX = expanded ? bounds.minX + 8 : bounds.minX + sizes.leading.width + inlineSpacing
        let editorY = expanded ? bounds.minY + 8 : bounds.minY + (sizes.height - sizes.editor.height) / 2
        subviews[1].place(at: CGPoint(x: editorX, y: editorY), anchor: .topLeading,
                          proposal: ProposedViewSize(sizes.editor))
        subviews[2].place(at: CGPoint(x: bounds.maxX - sizes.trailing.width, y: controlsY + (sizes.controlsHeight - sizes.trailing.height) / 2),
                          anchor: .topLeading, proposal: ProposedViewSize(sizes.trailing))
    }

    private func measure(_ proposal: ProposedViewSize, subviews: Subviews) -> Sizes {
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[2].sizeThatFits(.unspecified)
        let idealWidth = leading.width + subviews[1].sizeThatFits(.unspecified).width + trailing.width + inlineSpacing * 2
        let offeredWidth = proposal.width ?? idealWidth
        let width = max(0, offeredWidth.isFinite ? offeredWidth : idealWidth)
        let editorWidth = max(0, expanded ? width - 16 : width - leading.width - trailing.width - inlineSpacing * 2)
        let editor = subviews[1].sizeThatFits(ProposedViewSize(width: editorWidth, height: nil))
        let controlsHeight = max(leading.height, trailing.height)
        let height = expanded ? 8 + editor.height + 8 + controlsHeight : max(editor.height, controlsHeight)
        return Sizes(width: width, height: height, editor: editor, leading: leading, trailing: trailing,
                     controlsHeight: controlsHeight)
    }

    private struct Sizes {
        let width: CGFloat
        let height: CGFloat
        let editor: CGSize
        let leading: CGSize
        let trailing: CGSize
        let controlsHeight: CGFloat
    }
    private var inlineSpacing: CGFloat {
        #if os(macOS)
        8
        #else
        4
        #endif
    }
}

#if os(macOS)
/// Reports whether a transcript row is on screen, where macOS supports it.
private struct DesktopScrollVisibility: ViewModifier {
    @Binding var visible: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        } else { content }
    }
}

/// Desktop transcript bookkeeping that must not re-render the conversation:
/// the last scroll geometry and the messages derived for display.
private final class DesktopTranscriptMemory {
    var previousMetrics: ConversationScrollMetrics?
    private var cached: (source: [ChatMessage], streamID: String?, visible: [ChatMessage])?

    /// Re-derive only when the transcript or its streaming message changes.
    /// An unchanged array shares storage, so the comparison is immediate.
    func visibleMessages(from messages: [ChatMessage], streaming streamID: String?) -> [ChatMessage] {
        if let cached, cached.streamID == streamID, cached.source == messages { return cached.visible }
        let visible = messages.compactMap { $0.displayMessage(streaming: $0.id == streamID) }
        cached = (messages, streamID, visible)
        return visible
    }
}
#endif

private struct TranscriptScrollInteraction: ViewModifier {
    @Binding var interacting: Bool
    @Binding var animating: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollPhaseChange { _, phase in
                interacting = phase == .tracking || phase == .interacting || phase == .decelerating
                animating = phase == .animating
            }
        } else { content }
    }
}

private struct ConversationScrollMetricsKey: PreferenceKey {
    static var defaultValue: ConversationScrollMetrics { ConversationScrollMetrics() }
    static func reduce(value: inout ConversationScrollMetrics, nextValue: () -> ConversationScrollMetrics) {
        let next = nextValue()
        if let content = next.content { value.content = content }
        if let height = next.viewportHeight { value.viewportHeight = height }
    }
}

private struct ComposerHitAreasKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] { [:] }
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
