import SwiftData
import SwiftUI

enum ConversationLevel: String, CaseIterable, Identifiable {
    case beginner, intermediate, advanced

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var guidance: String {
        switch self {
        case .beginner: return "Use very simple words and short sentences. Mostly present tense."
        case .intermediate: return "Use everyday vocabulary and a natural mix of tenses and connectors."
        case .advanced: return "Text naturally as you would with a native, using idioms and varied grammar."
        }
    }
}

struct ConversationView: View {
    /// When set, this is a TARGETED lesson-review session locked to one note: the
    /// note picker/toggle is replaced by a fixed banner and the coach is steered to
    /// drill the lesson's grammar structures. Nil = the normal free-form practice.
    var lesson: StudyDocument? = nil

    @Environment(\.modelContext) private var context
    @Environment(Coach.self) private var coach
    @Query(sort: \StudyDocument.importedAt, order: .reverse) private var documents: [StudyDocument]
    /// Notes for the pickers and the default context: most recent lesson first.
    private var lessons: [StudyDocument] { StudyDocument.newestFirst(documents) }
    @Query(sort: \ChatSession.updatedAt, order: .reverse) private var savedChats: [ChatSession]

    @AppStorage("conversation.level") private var level: ConversationLevel = .beginner
    @AppStorage("conversation.showTranslations") private var showTranslations = false
    @State private var topic: String = ""
    @State private var useNotes = false
    @State private var sourceDoc: StudyDocument?

    /// The saved chat being continued; nil while on the setup screen.
    @State private var session: ChatSession?
    @State private var messages: [ChatTurn] = []
    @State private var draft: String = ""
    @State private var sending = false
    @State private var errorText: String?
    @State private var showAllChats = false
    @FocusState private var composerFocused: Bool

    /// How many recent turns are sent to the model. Bounds the cost of a long
    /// chat: without it every message re-sends the entire history.
    private static let historyWindow = 24

    var body: some View {
        VStack(spacing: 0) {
            AIStatusBanner()
            if session == nil {
                setupCard
            } else {
                transcript
                composer
            }
        }
        .background(PracticeBackground())
        // Inside a chat the title names the thread, like Messages.
        .navigationTitle(session?.title ?? (lesson == nil ? "Conversation" : "Review"))
        .inlineNavigationTitle(session != nil)
        .toolbar {
            // Free practice sits at the root of its tab, so a chat gets a
            // Messages-style "Chats" back button. Lesson review is already a
            // pushed screen with its own back button, so it keeps "New chat".
            if lesson == nil, session != nil {
                ToolbarItem(placement: .navigation) {
                    Button {
                        leaveChat()
                    } label: {
                        Label("Chats", systemImage: "chevron.backward")
                            .labelStyle(.titleAndIcon)
                    }
                    .help("Back to your chats (this one is saved)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $showTranslations) {
                    Label("Translations", systemImage: "character.bubble")
                }
                .toggleStyle(.button)
                .help("Show English translations of the coach's replies")
            }
            if lesson != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        leaveChat()
                    } label: {
                        Label("New chat", systemImage: "square.and.pencil")
                    }
                    .disabled(session == nil)
                    .help("Finish this chat (it stays in Recent chats) and start another")
                }
            }
        }
    }

    // MARK: - Setup

    /// Saved chats relevant here: this lesson's reviews, or all free-form chats.
    private var relevantChats: [ChatSession] {
        savedChats.filter { chat in
            if let lesson { return chat.isLessonReview && chat.document === lesson }
            return !chat.isLessonReview
        }
    }

    private static let collapsedChatCount = 6

    private var recentChats: [ChatSession] {
        showAllChats ? relevantChats : Array(relevantChats.prefix(Self.collapsedChatCount))
    }

    private var setupCard: some View {
        ScrollView {
            VStack(spacing: 26) {
                if let lesson {
                    SetupHero(
                        systemImage: "bubble.left.and.bubble.right.fill",
                        title: "Review by texting",
                        subtitle: "Chat in Korean with your coach, who keeps steering the conversation so you reuse the grammar and vocabulary from “\(lesson.title).”"
                    )
                } else {
                    SetupHero(
                        systemImage: "bubble.left.and.bubble.right.fill",
                        title: "Korean texting practice",
                        subtitle: "Text back and forth with your AI coach in Korean. It replies like a friend over messages and gently corrects your mistakes as you go."
                    )
                }

                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Level")
                        PillPicker(items: ConversationLevel.allCases, selection: $level) { $0.label }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        FieldLabel(text: "Topic")
                        TextField("Optional — e.g. ordering coffee", text: $topic)
                            .softField()
                    }
                    if lesson != nil {
                        // Locked to one lesson: no note picker, just the theme
                        // suggestions so the student can steer within the lesson.
                        if !activeThemes.isEmpty {
                            VStack(alignment: .leading, spacing: 12) { themeChips }
                        }
                    } else if !documents.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle(isOn: $useNotes) {
                                Label("Use vocab from my notes", systemImage: "book.closed")
                                    .font(.subheadline.weight(.medium))
                            }
                            .toggleStyle(.switch)
                            .tint(Theme.accent)
                            if useNotes {
                                Picker("Note", selection: $sourceDoc) {
                                    Text("Most recent note").tag(Optional<StudyDocument>.none)
                                    ForEach(lessons) { Text($0.title).tag(Optional($0)) }
                                }
                                .labelsHidden()
                                if !activeThemes.isEmpty {
                                    themeChips
                                }
                            }
                        }
                        .animation(.easeInOut(duration: 0.2), value: useNotes)
                    }
                }
                .cardSurface()
                .frame(maxWidth: 440)

                VStack(spacing: 8) {
                    Button {
                        startConversation()
                    } label: {
                        if sending {
                            ProgressView().controlSize(.small).tint(.white)
                        } else {
                            Label("Start chatting", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.primary)
                    .disabled(!coach.canUseAI || sending)
                    if let errorText {
                        Text(errorText).font(.caption).foregroundStyle(Theme.danger)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 440)

                if !recentChats.isEmpty { recentChatsList }
            }
            .padding(.vertical, 32)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var recentChatsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel(text: "Your chats — pick up where you left off")
            ForEach(recentChats) { chat in
                Button {
                    resume(chat)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left.fill").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(chat.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(chat.lastLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(chat.updatedAt.formatted(.relative(presentation: .named)))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 9).padding(.horizontal, 12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        context.delete(chat)
                        try? context.save()
                    } label: {
                        Label("Delete chat", systemImage: "trash")
                    }
                }
            }
            if relevantChats.count > Self.collapsedChatCount {
                Button(showAllChats ? "Show fewer" : "Show all \(relevantChats.count) chats") {
                    withAnimation { showAllChats.toggle() }
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: 440)
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(messages) { turn in
                        ChatBubble(turn: turn, showTranslation: showTranslations)
                            .id(turn.id)
                    }
                    if sending {
                        TypingIndicator().id("typing")
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear { proxy.scrollTo(messages.last?.id, anchor: .bottom) }
            .onChange(of: messages.count) { _, _ in
                withAnimation { proxy.scrollTo(messages.last?.id, anchor: .bottom) }
            }
            .onChange(of: sending) { _, isSending in
                if isSending { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
            }
        }
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(spacing: 6) {
            if let errorText {
                HStack(alignment: .firstTextBaseline) {
                    Text(errorText).font(.caption).foregroundStyle(Theme.danger)
                    Spacer(minLength: 8)
                    if messages.last?.role == .me, !sending {
                        Button("Retry") { requestReply() }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("한국어로 입력하세요…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .softField(corner: 18)
                    .answerInput()
                    .focused($composerFocused)
                    .onSubmit { send() }
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSend ? AnyShapeStyle(Theme.brandGradient) : AnyShapeStyle(Color.secondary.opacity(0.35)))
                        .shadow(color: canSend ? Theme.accent.opacity(0.3) : .clear, radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .animation(.easeOut(duration: 0.15), value: canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var canSend: Bool {
        coach.canUseAI && !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - System prompt

    private func systemPrompt(for session: ChatSession) -> String {
        systemPrompt(level: ConversationLevel(rawValue: session.level) ?? .beginner,
                     topic: session.topic,
                     lessonContext: session.document?.practiceContext,
                     isLessonReview: session.isLessonReview)
    }

    /// The core texting-partner prompt, shared with the Korean check so the
    /// eval exercises exactly what users get.
    static func basePrompt(level: ConversationLevel) -> String {
        """
        You are 코치, a warm, patient Korean texting partner for a language learner. \
        You are chatting over text messages, so write like a friend texting: short, \
        casual, natural. Level: \(level.rawValue). \(level.guidance)

        Keep each text reply concise (1-3 short sentences) and always keep the \
        conversation going by asking a question or inviting a response.

        Write "reply" in pure Korean only. Never add romanization, pronunciation, \
        or transliteration (e.g. "(jal ji-nae-se-yo?)") — the English goes in \
        "translation", not in the reply.

        Whenever the student writes something, check their Korean for mistakes \
        (grammar, particles, word choice, naturalness).

        Respond ONLY with JSON (no markdown fences) with these keys:
        "reply": your natural Korean text reply to continue the conversation,
        "translation": an English translation of your reply,
        "hasErrors": true/false — whether the student's last message had mistakes,
        "correction": if hasErrors, the corrected/natural Korean version of what they wrote, else "",
        "note": if hasErrors, a brief English explanation of the fix (1-2 sentences), else "".
        """
    }

    /// The brief for Apple's small on-device model (see `OnDeviceChat`): much
    /// shorter than the cloud prompt, no JSON, no correction duty.
    static func onDeviceBrief(level: ConversationLevel, topic: String, lessonContext: String?) -> String {
        var p = """
        You are 코치, a friendly Korean texting buddy for a language learner. \(level.guidance)
        Text back like a friend: one or two short sentences of natural Korean, never romanization.
        Reply to what the student just said, then ask one simple question about it. \
        Don't repeat your earlier messages or fall back on stock phrases.
        """
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        if !topic.isEmpty { p += "\nTopic: \(topic)." }
        if let lessonContext, !lessonContext.isEmpty {
            p += "\nWhere it fits, use words from the student's lesson:\n\(lessonContext.prefix(600))"
        }
        return p
    }

    private func onDeviceBrief(for session: ChatSession) -> String {
        Self.onDeviceBrief(level: ConversationLevel(rawValue: session.level) ?? .beginner,
                           topic: session.topic, lessonContext: session.document?.practiceContext)
    }

    private func systemPrompt(
        level: ConversationLevel, topic: String, lessonContext: String?, isLessonReview: Bool
    ) -> String {
        var p = Self.basePrompt(level: level)
        if !topic.trimmingCharacters(in: .whitespaces).isEmpty {
            p += "\n\nToday's topic/scenario: \(topic)."
        }
        if let context = lessonContext {
            if isLessonReview {
                // Targeted review: drill the lesson's grammar hard. Topics can roam,
                // but the grammar structures should recur across most replies.
                p += """


                The student just studied the lesson below and is REVIEWING it to \
                cement it. In the MAJORITY of your messages, use the lesson's grammar \
                structures (see KEY STRUCTURE and GRAMMAR) and steer the chat so the \
                student naturally has to use them back — ask questions that invite \
                those patterns. Favor the lesson's vocabulary. You may range beyond \
                the exact lesson topics, but keep the grammar focus throughout. Do \
                not mention that you were given notes.

                LESSON:
                \(context)
                """
            } else {
                p += """


                The student is studying the lesson below. Naturally weave this vocabulary \
                and these grammar points into the conversation so they get to practice them, \
                without forcing it. Do not mention that you were given notes.

                LESSON NOTES:
                \(context)
                """
            }
        }
        return p
    }

    /// The note feeding a new chat: the locked review lesson when present,
    /// otherwise whichever note the user opted into (if any).
    private var contextDocument: StudyDocument? {
        if let lesson { return lesson }
        return useNotes ? (sourceDoc ?? lessons.first) : nil
    }

    /// Themes of the note currently feeding the chat — the tappable topic
    /// suggestions. Empty until the note has a distilled memory with a THEMES line.
    private var activeThemes: [String] { contextDocument?.themes ?? [] }

    /// Tappable chips of the lesson's themes, plus a "surprise me" that rotates
    /// through them — so the same lesson topics can be practiced over and over.
    private var themeChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Practice a theme from this lesson")
                .font(.caption).foregroundStyle(.secondary)
            FlowLayout(spacing: 8) {
                ForEach(activeThemes, id: \.self) { theme in
                    Button { topic = (topic == theme) ? "" : theme } label: { Text(theme) }
                        .buttonStyle(ChipStyle(selected: topic == theme))
                }
                Button {
                    let pool = activeThemes.filter { $0 != topic }
                    topic = (pool.isEmpty ? activeThemes : pool).randomElement() ?? topic
                } label: {
                    Label("Surprise me", systemImage: "dice")
                }
                .buttonStyle(ChipStyle(selected: false))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private func startConversation() {
        errorText = nil
        sending = true
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let document = contextDocument
        let title = !trimmedTopic.isEmpty ? trimmedTopic
            : (document?.title ?? "Chat · \(Date().formatted(date: .abbreviated, time: .shortened))")
        let chosenLevel = level
        let isReview = lesson != nil
        let prompt = systemPrompt(level: chosenLevel, topic: trimmedTopic,
                                  lessonContext: document?.practiceContext, isLessonReview: isReview)
        let brief = Self.onDeviceBrief(level: chosenLevel, topic: trimmedTopic,
                                       lessonContext: document?.practiceContext)
        // The opener is an instruction, not part of the visible transcript.
        let opener = ChatMessage(role: .user, content: "(Start the conversation in Korean. Greet me and ask an opening question.)")
        Task {
            do {
                let parsed = try await coach.conversationTurn(cloudSystem: prompt, onDeviceBrief: brief,
                                                              messages: [opener])
                // Saved only once the coach has actually replied, so a failed
                // start doesn't leave an empty chat behind.
                let newSession = ChatSession(title: title, level: chosenLevel.rawValue, topic: trimmedTopic,
                                             document: nil, isLessonReview: isReview)
                context.insert(newSession)
                newSession.document = document
                messages = [ChatTurn(role: .coach, text: parsed.reply, translation: parsed.translation)]
                newSession.turns = messages
                try? context.save()
                session = newSession
                sending = false
                composerFocused = true
            } catch {
                errorText = error.localizedDescription
                sending = false
            }
        }
    }

    private func resume(_ chat: ChatSession) {
        errorText = nil
        messages = chat.turns
        session = chat
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending, coach.canUseAI, let session else { return }
        draft = ""
        messages.append(ChatTurn(role: .me, text: text))
        session.turns = messages
        try? context.save()
        StudyActivity.record(.message, in: context)
        requestReply()
    }

    /// Asks the coach to respond to the transcript as it stands (also the
    /// "Retry" path after a failed send).
    private func requestReply() {
        guard let session, !sending else { return }
        errorText = nil
        sending = true
        // Clean history for the model: Korean text only, most recent turns.
        let history = messages.suffix(Self.historyWindow).map {
            ChatMessage(role: $0.role == .coach ? .assistant : .user, content: $0.text)
        }
        let prompt = systemPrompt(for: session)
        let brief = onDeviceBrief(for: session)
        Task {
            do {
                let parsed = try await coach.conversationTurn(cloudSystem: prompt, onDeviceBrief: brief,
                                                              messages: Array(history))
                // Attach the correction to the user's message it refers to.
                if parsed.hasErrors, let idx = messages.lastIndex(where: { $0.role == .me }) {
                    messages[idx].correction = CorrectionInfo(corrected: parsed.correction, note: parsed.note)
                }
                messages.append(ChatTurn(role: .coach, text: parsed.reply, translation: parsed.translation))
                session.turns = messages
                try? context.save()
                sending = false
            } catch {
                errorText = error.localizedDescription
                sending = false
            }
        }
    }

    /// Back to the setup screen. The chat stays saved under Recent chats.
    private func leaveChat() {
        session = nil
        messages = []
        errorText = nil
        draft = ""
    }
}
