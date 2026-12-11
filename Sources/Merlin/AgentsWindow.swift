import AppKit
import SwiftUI

// The Agents window (Merlin: "the same size as Merlin's library, and in that size box there should be different chat
// boxes for the agents I have"). The Library's own window (`LibraryWindow.makePanel`: size, style, theme), with the
// agents on the left (new, edit, delete after a yes) and the chat of the selected agent on the right: its messages,
// a live "thinking" bubble with the agent's orb, the time, the cost and Stop, and a field to give it a task (Return
// sends, Escape closes). The dock's Agents orb opens it: `AgentsWindow.open()`.
//
// 2026-11-27 refinement (design skills: emil-design-eng, apple-design; motion.dev's defaults): each agent has its own
// SF Symbol and colour; while it works, its mark becomes a thinking orb (the Thinking line's orbs, a still frame under
// Reduce Motion). New messages arrive with a critically damped spring (no bounce, about 0.3 s) and a 6 pt rise; under
// Reduce Motion only a fade. Keyboard actions (Return, Escape) never animate.

enum AgentsWindow {
    private static var panel: LibraryPanel?

    /// Opens the window (or brings it forward), with `select` chosen when given.
    static func open(select: UUID? = nil) {
        guard let store = AgentBots.shared else { return }
        if panel == nil {
            let p = LibraryWindow.makePanel(ThemedRoot { AgentsView(store: store, pool: store.pool) }, size: size)
            p.title = "Merlin Agents"
            // A smaller floor than the Library's (the panel's own delegate only holds that floor).
            p.delegate = floorKeeper
            p.setContentSize(size)
            p.contentMinSize = size
            p.center()
            panel = p
        }
        if let select { NotificationCenter.default.post(name: .agentsSelect, object: select) }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }

    /// The compact window: 900 x 620, also its smallest size.
    static let size = CGSize(width: 900, height: 620)
    static let sidebarWidth: CGFloat = 200
    private static let floorKeeper = Floor()

    /// Keeps your resizing at or above `size` (the Library's floor is wider than this window).
    private final class Floor: NSObject, NSWindowDelegate {
        func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
            let min = sender.frameRect(forContentRect: NSRect(origin: .zero, size: AgentsWindow.size)).size
            return NSSize(width: max(frameSize.width, min.width), height: max(frameSize.height, min.height))
        }
    }

    static func close() { panel?.orderOut(nil) }
    static var isOpen: Bool { debugOpen || (panel?.isVisible ?? false) }
    /// Tests only: draw the chat as if the window were open (the one-time effects play).
    static var debugOpen = false
}

extension Notification.Name {
    static let agentsSelect = Notification.Name("merlin.agents.select")
}

// MARK: Look

/// An agent's colour for text and marks (its name in a group, its step line, a chip): the colour of its picture
/// (`AgentAvatarLook`), at 4.5:1 on the window in both themes.
struct AgentLook: Equatable {
    let color: Color

    /// The result cards' colours (`AgentCardView.style`), not an agent's.
    static let palette: [Color] = [
        Color(red: 0.36, green: 0.52, blue: 0.95), // blue
        Color(red: 0.20, green: 0.66, blue: 0.56), // teal
        Color(red: 0.86, green: 0.47, blue: 0.24), // amber
        Color(red: 0.70, green: 0.42, blue: 0.90), // violet
        Color(red: 0.90, green: 0.36, blue: 0.48), // rose
        Color(red: 0.42, green: 0.66, blue: 0.28), // green
    ]

    static func of(_ bot: AgentBot) -> AgentLook { AgentLook(color: Color(nsColor: bot.avatar.colour.text)) }

    /// The orb that fits what the agent does now.
    static func orbState(_ job: AgentJobView) -> Orb.State {
        if job.state == .waiting { return .breathing }
        let s = job.step.lowercased()
        if s.contains("search") || s.contains("web") { return .searching }
        if s.contains("reading") || s.contains("looking") { return .connecting }
        if s.contains("writ") || s.contains("draft") || s.contains("note") { return .composing }
        return .working
    }
}

/// The agent's mark: its picture. `live` (the roster row, the chat header, the group header): the picture shows the
/// agent's state (`AgentLiveAvatar`); it replaces the thinking orb that stood here while an agent worked. The chat
/// bubbles keep the still picture. Hover: the current step, or the role line when the agent has no job.
/// A tooltip, or none at all (nil).
struct AgentMarkHelp: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

struct AgentMark: View {
    let bot: AgentBot
    let job: AgentJobView?
    var size: CGFloat = 30
    /// The agent's last ended job (`pool.history`): a job that just ended well plays the done hop.
    var ended: AgentJobView? = nil
    /// The picture's own tooltip (the step or role). Off inside a button that gives one tooltip for both.
    var hover = true
    var live = false
    /// Slice 3: the agents' own pictures (set at the window's root).
    @Environment(\.agentPhotos) private var photos

    var body: some View {
        let photo = photos.photo(bot.id)
        Group {
            if live {
                AgentLiveAvatar(look: bot.avatar, state: AgentAvatarState.current(running: job, ended: ended), size: size,
                                seed: AgentLiveAvatar.seed(bot.id), photo: photo)
            } else {
                AgentAvatar(look: bot.avatar, size: size, photo: photo)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .modifier(AgentMarkHelp(text: hover ? AgentAvatarState.hoverText(job: job, role: bot.role) : nil))
        .accessibilityHidden(true)
    }
}

/// Pressable rows and chips: a small press (0.98), fast in and out; no movement under Reduce Motion.
struct AgentPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !Motion.reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private typealias PressStyle = AgentPressStyle

// MARK: Window

struct AgentsView: View {
    /// The accessibility label (and tooltip) of the chat header's Edit button, for an agent or a group.
    static func editLabel(_ name: String) -> String { "Edit \(name)" }
    @ObservedObject var store: AgentBots
    @ObservedObject var pool: AgentPool
    @State private var selected: UUID?
    @State private var creating = false
    @State private var renaming: AgentBot?
    @State private var deleting: AgentBot?
    @State private var hovered: UUID?
    /// Slice 6: the open group chat (nil: an agent's chat).
    @State private var selectedGroup: UUID?
    @State private var groupSheet: AgentGroupDraft?
    @State private var deletingGroup: AgentGroup?
    /// Chrome stage 2: agents may click and type in Chrome (off unless the user turns it on).
    @AppStorage("agentChromeActs") private var chromeActs = false
    @Namespace private var rows
    /// Pictures only: the Routines list opens at once.
    private let showRoutines: Bool

    init(store: AgentBots, pool: AgentPool, selected: UUID? = nil, showRoutines: Bool = false, group: UUID? = nil) {
        self.store = store
        self.pool = pool
        self.showRoutines = showRoutines
        _selected = State(initialValue: selected)
        _selectedGroup = State(initialValue: group)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: AgentsWindow.sidebarWidth)
                .background(Ink.low)
            Rectangle().fill(Ink.outline.opacity(0.25)).frame(width: 1)
            if let gid = selectedGroup, store.groups.group(gid) != nil {
                AgentGroupChatView(store: store, pool: pool, groups: store.groups, groupID: gid,
                                   onEdit: { groupSheet = AgentGroupDraft(editing: gid) })
                    .id(gid)
            } else if let bot = store.bots.first(where: { $0.id == (selected ?? store.defaultBot?.id) }) {
                AgentChatView(store: store, pool: pool, schedules: store.schedules, bot: bot, onEdit: { renaming = bot }, routinesOpen: showRoutines)
                    .id(bot.id)
            } else {
                Text("Make an agent to start.").font(Font.geist(13)).foregroundStyle(Ink.onVariant)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Ink.lowest)
        .onExitCommand { AgentsWindow.close() }
        .onReceive(NotificationCenter.default.publisher(for: .agentsSelect)) { n in selected = n.object as? UUID; selectedGroup = nil }
        .sheet(item: $groupSheet) { draft in
            AgentGroupSheet(store: store, draft: draft) { id in selectedGroup = id }
        }
        .confirmationDialog("Delete the group “\(deletingGroup?.name ?? "")” and its messages?", isPresented: Binding(get: { deletingGroup != nil }, set: { if !$0 { deletingGroup = nil } })) {
            Button("Delete", role: .destructive) {
                if let g = deletingGroup { store.groups.delete(g.id); if selectedGroup == g.id { selectedGroup = nil } }
                deletingGroup = nil
            }
            Button("Cancel", role: .cancel) { deletingGroup = nil }
        } message: {
            Text("The agents and their own chats stay. This can't be undone.")
        }
        .sheet(isPresented: $creating) { AgentEditSheet(title: "New agent", bot: nil) { name, role, model, effort, rules, look, photo in
            guard AgentRules.problem(rules) == nil, let b = store.create(name: name, role: role, model: model) else { return .refused }
            store.setEffort(effort, bot: b.id)
            store.setLook(look, bot: b.id)
            // Repair 3a: the agent exists now, so the sheet closes; a picture that did not save says so in its chat.
            store.applyPhotoOnCreate(photo, bot: b.id)
            _ = store.setRules(rules, bot: b.id)
            selected = b.id
            return .saved
        } }
        .sheet(item: $renaming) { b in AgentEditSheet(title: "Edit \(b.name)", bot: b, store: store) { name, role, model, effort, rules, look, photo in
            guard AgentRules.problem(rules) == nil, store.update(b.id, name: name, role: role, model: model) else { return .refused }
            store.setEffort(effort, bot: b.id)
            store.setLook(look, bot: b.id)
            // The picture only once the rest saved: a refused Save keeps the sheet open with nothing written.
            guard store.setRules(rules, bot: b.id) == nil else { return .refused }
            // Repair 3a: a picture that did not save keeps the sheet open with its line (Save tries again).
            if let f = store.applyPhoto(photo, bot: b.id) { return .photoNotSaved(f) }
            return .saved
        } }
        .confirmationDialog("Delete the agent “\(deleting?.name ?? "")” and its chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let d = deleting, store.delete(d.id), selected == d.id { selected = store.defaultBot?.id }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            // Pre-install review 5: routines this agent made for other agents stay, with its rules as they are now.
            let made = deleting.map { store.schedules.createdForOthers(by: $0.id).count } ?? 0
            Text(made == 0 ? "This can't be undone." : "This can't be undone. It created \(made) routine\(made == 1 ? "" : "s") for other agents: \(made == 1 ? "it stays" : "they stay"), with this agent's rules as they are now.")
        }
        .environment(\.agentPhotos, AgentPhotoBook(store: store, version: store.photoVersion))
    }

    private var working: Int { store.bots.filter { store.runningJob($0.id) != nil }.count }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Agents").font(Font.geist(15, .semibold)).tracking(-0.2).foregroundStyle(Ink.onSurface)
                if working > 0 {
                    Text("\(working) working").font(Font.geist(11, .medium)).foregroundStyle(Ink.accent)
                        .contentTransition(.numericText())
                }
                Spacer()
                Button { creating = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Ink.high, in: Circle())
                }
                .buttonStyle(PressStyle())
                .foregroundStyle(Ink.onSurface)
                .help("New agent")
                .accessibilityLabel("New agent")
                .disabled(store.bots.count >= AgentBots.maxBots)
            }
            .padding(.horizontal, 14)
            .padding(.top, 38) // under the window's three buttons
            .padding(.bottom, 10)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.bots) { b in row(b) }
                    groupsSection
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            Toggle(isOn: $chromeActs) {
                Text("Let agents click and type in Chrome")
                    .font(Font.geist(11))
                    .foregroundStyle(Ink.onVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .padding(.horizontal, 14).padding(.top, 8)
            .help("Off: agents only read pages. On: they can click and type. Merlin asks you before a step that looks like it sends, buys, deletes or saves. It reads this from the page, so it can miss one: turn it on only for tasks you watch.")
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "shield.lefthalf.filled").font(.system(size: 10)).padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    // S2b: dollars only while the money switch is on; off, the time and the slots are the limits.
                    Text(MoneyGates.on ? String(format: "$%.2f a task · $%.2f a day", pool.profile.budgetUSD ?? 0, AgentPool.dailyCapUSD)
                         : "\(Int(AgentLoop.taskTimeLimit / 60)) min a task, \(AgentPool.size) at once")
                    Text(MoneyGates.on ? "\(AgentPool.size) at once · asks before it acts" : "asks before it acts")
                }
            }
            .font(Font.geist(10.5).monospacedDigit())
            .foregroundStyle(Ink.onVariant)
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .help("Each agent asks you before it sends, adds, buys or deletes anything.")
        }
    }

    /// Slice 6: the Groups list under the agents (only Merlin's clicks make, change or delete a group).
    private var groupsSection: some View {
        VStack(spacing: 2) {
            HStack {
                Text("Groups").font(Font.geist(11, .semibold)).foregroundStyle(Ink.onVariant)
                Spacer()
                Button { groupSheet = AgentGroupDraft(editing: nil) } label: {
                    Image(systemName: "plus").font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(Ink.high, in: Circle())
                }
                .buttonStyle(PressStyle())
                .foregroundStyle(Ink.onSurface)
                .help("New group")
                .accessibilityLabel("New group")
                .disabled(store.groups.groups.count >= AgentGroupStore.maxGroups || store.bots.count < AgentGroupStore.minMembers)
            }
            .padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 2)
            if store.groups.groups.isEmpty {
                Text("Ask several agents at once with @.").font(Font.geist(11)).foregroundStyle(Ink.onVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.bottom, 4)
            }
            ForEach(store.groups.groups) { g in groupRow(g) }
        }
    }

    private func groupRow(_ g: AgentGroup) -> some View {
        let isSel = selectedGroup == g.id
        let members = g.members.compactMap { id in store.bots.first { $0.id == id } }
        let busy = store.groups.running[g.id]?.count ?? 0
        let subtitle = busy > 0 ? "\(busy) working" : members.map(\.name).joined(separator: ", ")
        let groupJobs = AgentGroupMarks.jobs(members, running: store.groups.running[g.id] ?? [:], pool: pool.jobs)
        return Button {
            withAnimation(AgentMotion.arriveOrFade) { selectedGroup = g.id }
        } label: {
            HStack(spacing: 9) {
                AgentGroupMarks(bots: members, size: 28, jobs: groupJobs, ended: AgentGroupMarks.ended(members, history: pool.history))
                VStack(alignment: .leading, spacing: 1) {
                    Text(g.name).font(Font.geist(13, .medium)).foregroundStyle(Ink.onSurface).lineLimit(1)
                    Text(subtitle).font(Font.geist(11)).foregroundStyle(busy > 0 ? Ink.accent : Ink.onVariant).lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background {
                if isSel {
                    if Motion.reduceMotion {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.high).transition(.opacity)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.high)
                            .matchedGeometryEffect(id: "selected", in: rows)
                    }
                } else if hovered == g.id {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.high.opacity(0.5))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovered = $0 ? g.id : (hovered == g.id ? nil : hovered) }
        .contextMenu {
            Button("Edit…") { groupSheet = AgentGroupDraft(editing: g.id) }
            Button("Delete…", role: .destructive) { deletingGroup = g }
        }
        .accessibilityLabel("Group \(g.name), \(subtitle)")
    }

    private func row(_ b: AgentBot) -> some View {
        let isSel = selectedGroup == nil && b.id == (selected ?? store.defaultBot?.id)
        let job = store.runningJob(b.id)
        let subtitle = job.map { $0.state == .waiting ? "Waiting for your yes" : $0.step } ?? (b.role.isEmpty ? AgentBot.modelTitle(b.model) : b.role)
        let unread = isSel ? 0 : (store.unread[b.id] ?? 0)
        return Button {
            withAnimation(AgentMotion.arriveOrFade) { selected = b.id; selectedGroup = nil }
        } label: {
            HStack(spacing: 9) {
                AgentMark(bot: b, job: job, size: 28, ended: pool.history.first { $0.botID == b.id }, live: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(b.name).font(Font.geist(13, .medium)).foregroundStyle(Ink.onSurface).lineLimit(1)
                    Text(subtitle).font(Font.geist(11))
                        .foregroundStyle(job?.state == .waiting ? Color.orange : (job != nil ? AgentLook.of(b).color : Ink.onVariant))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if unread > 0 {
                    // News the user hasn't seen: a held question, a routine's answer.
                    Text("\(unread)").font(Font.geist(10.5, .semibold).monospacedDigit())
                        .foregroundStyle(Ink.onAccent)
                        .padding(.horizontal, 5.5).frame(minWidth: 17, minHeight: 17)
                        .background(Ink.accent, in: Capsule())
                        .contentTransition(.numericText())
                        .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
                }
            }
            .animation(AgentMotion.arriveOrFade, value: unread)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background {
                // Entry 9: one highlight glides between rows (house spring); under Reduce Motion it fades in place.
                if isSel {
                    if Motion.reduceMotion {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.high).transition(.opacity)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.high)
                            .matchedGeometryEffect(id: "selected", in: rows)
                    }
                } else if hovered == b.id {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.high.opacity(0.5))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hovered = $0 ? b.id : (hovered == b.id ? nil : hovered) }
        .contextMenu {
            Button("Edit…") { renaming = b }
            if b.name != AgentBot.defaultName { Button("Delete…", role: .destructive) { deleting = b } }
        }
        .accessibilityLabel("\(b.name), \(subtitle)" + (unread > 0 ? ", \(unread) new" : ""))
    }
}

struct AgentChatView: View {
    @ObservedObject var store: AgentBots
    @ObservedObject var pool: AgentPool
    @ObservedObject var schedules: AgentScheduleStore
    let bot: AgentBot
    /// The header's Edit button: opens the same Edit sheet as the right-click "Edit…" (the sheet lives in AgentsView).
    var onEdit: () -> Void = {}
    /// The Routines list under the clock button.
    @State var routinesOpen = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    /// Messages on screen at the first look never play their arrival; a new one plays once.
    @State private var ledger = AgentMotion.Ledger()
    /// Answers whose finished step list is open.
    @State private var openSteps: Set<UUID> = []
    /// Send clicks (each fires the burst on the send button).
    @State private var sendBursts = 0
    /// The answer of a long task that just ended well: its mark gets the small celebration.
    @State private var celebrate: UUID?
    /// Slice A: the "Save as a task" draft open in the Teach sheet (one sheet for the whole chat, not one per row).
    @State private var saveDraft: AgentSelfTaught.Draft?

    /// Exactly these four, for every agent (a click fills the field; it doesn't send).
    static let quickStarts = ["Plan my study tonight", "Reply to my newest message", "Find sources for my essay", "What is on my calendar tomorrow"]
    /// A task longer than this that ends well gets the small celebration.
    static let celebrateAfter: TimeInterval = 20

    var body: some View {
        let job = store.runningJob(bot.id)
        let messages = store.messages(bot.id)
        ledger.seed(messages.map(\.id))
        if !AgentsWindow.isOpen { messages.forEach { ledger.record($0.id) } }
        return VStack(spacing: 0) {
            header(job)
            ScrollViewReader { proxy in
                ScrollView {
                    // Repair 6: a VStack, not a LazyVStack. Under a long answer the LazyVStack's prefetch queued a new layout
                    // transaction after each one (LazyLayoutViewCache.signalPrefetch), so the main thread never got free and
                    // the next run never started. A chat holds at most 200 messages (AgentBots.maxMessages), more only while its archive can't be saved.
                    VStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty && job == nil { empty }
                        ForEach(messages) { m in
                            let play = AgentsWindow.isOpen && !ledger.played(m.id)
                            Group {
                                if let a = m.approval { approvalCard(m, a) }
                                else if let sg = m.suggestion { AgentSuggestionCard(store: store, bot: bot, message: m.id, suggestion: sg) }
                                else { message(m, play: play) }
                            }
                            .id(m.id)
                                .merlinArrival(play: play)
                                .onAppear { ledger.record(m.id) }
                        }
                        if let job { thinking(job).id("thinking").merlinArrival() }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: messages.count) { _, _ in
                    withAnimation(Motion.reduceMotion ? nil : AgentMotion.arrive) { proxy.scrollTo("end") }
                }
                .onChange(of: job == nil) { _, _ in proxy.scrollTo("end") }
                .onChange(of: job?.steps?.count ?? 0) { _, _ in proxy.scrollTo("end") }
                .onAppear { proxy.scrollTo("end") }
            }
            .animation(AgentMotion.arriveOrFade, value: messages.count)
            .animation(AgentMotion.arriveOrFade, value: job == nil)
            composer(job)
        }
        .overlay(alignment: .topTrailing) {
            if routinesOpen {
                RoutinesPanel(schedules: schedules, bot: bot) { withAnimation(AgentMotion.arriveOrFade) { routinesOpen = false } }
                    .padding(.top, 54).padding(.trailing, 16)
                    .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)).combined(with: .scale(scale: 0.98, anchor: .topTrailing)))
            }
        }
        .onAppear { focused = true; if !Motion.still { store.markRead(bot.id) } }
        .onChange(of: messages.count) { _, _ in if AgentsWindow.isOpen { store.markRead(bot.id) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if AgentsWindow.isOpen { store.markRead(bot.id) }
        }
        .onChange(of: messages.last?.id) { _, id in celebrateIfLong(messages.last, id: id) }
        .sheet(item: $saveDraft) { d in AgentTeachSheet(store: store, bot: bot.id, task: nil, draft: d) }
    }

    /// The small celebration: once, for an answer of a task that ran over 20 s and ended well, while the window is open.
    private func celebrateIfLong(_ m: AgentMessage?, id: UUID?) {
        guard let m, m.id == id, m.role == .agent, m.state == .done, AgentsWindow.isOpen, let jobID = m.jobID,
              let j = pool.history.first(where: { $0.id == jobID }), let start = j.started,
              (j.ended ?? Date()).timeIntervalSince(start) > Self.celebrateAfter else { return }
        celebrate = m.id
        // Cleared after the burst, so a row scrolled away and back doesn't fire it again.
        DispatchQueue.main.asyncAfter(deadline: .now() + Burst.duration + 0.1) { if celebrate == m.id { celebrate = nil } }
    }

    private func header(_ job: AgentJobView?) -> some View {
        HStack(spacing: 10) {
            Button(action: onEdit) {
                HStack(spacing: 10) {
                    AgentMark(bot: bot, job: job, size: 28, ended: pool.history.first { $0.botID == bot.id }, hover: false, live: true)
                    Text(bot.name).font(Font.geist(14, .semibold)).tracking(-0.1).foregroundStyle(Ink.onSurface).lineLimit(1)
                    Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.onVariant.opacity(0.7))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .layoutPriority(1)
            .help(AgentAvatarState.editHelp(name: bot.name, job: job))
            .accessibilityLabel(AgentsView.editLabel(bot.name))
            Text(bot.role.isEmpty ? "Your agent" : bot.role).font(Font.geist(12)).foregroundStyle(Ink.onVariant).lineLimit(1)
            Spacer(minLength: 8)
            routinesButton
            Text(AgentBot.modelTitle(bot.model)).font(Font.geist(11, .medium)).foregroundStyle(Ink.onVariant)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Ink.container, in: Capsule())
                .help(AgentBot.modelHelp(bot.model))
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .padding(.top, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.outline.opacity(0.14)).frame(height: 1) }
    }

    /// The clock: this agent's routines (the count when it has any).
    private var routinesButton: some View {
        let count = schedules.of(bot: bot.id).filter(\.active).count
        return Button {
            withAnimation(AgentMotion.arriveOrFade) { routinesOpen.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 11, weight: .semibold))
                if count > 0 { Text("\(count)").font(Font.geist(11, .medium).monospacedDigit()).contentTransition(.numericText()) }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(routinesOpen ? Ink.high : Ink.container, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(routinesOpen ? Ink.onSurface : Ink.onVariant)
        .help("Routines: tasks \(bot.name) runs by itself")
        .accessibilityLabel("Routines, \(count)")
    }

    /// A question of a run that started by itself: it waits here (not in a dialog) until Allow, Don't allow, or the
    /// end of the wait (then it is no). After a quit it shows "Expired" and has no buttons.
    private func approvalCard(_ m: AgentMessage, _ a: AgentApproval) -> some View {
        let live = store.isLive(m.id) && a.outcome == nil
        let status: String = {
            switch a.outcome {
            case .allowed?: return "Allowed"
            case .refused?: return "Not allowed"
            case .noAnswer?: return "No answer, so it was not done"
            case nil: return live ? "Waiting for your yes" : "Expired"
            }
        }()
        return HStack(alignment: .top, spacing: 10) {
            AgentMark(bot: bot, job: nil, size: 24).padding(.top, 2)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: live ? "hand.raised.fill" : (a.outcome == .allowed ? "checkmark" : "xmark"))
                        .font(.system(size: 10, weight: .semibold))
                    Text(status).font(Font.geist(11, .medium))
                    Spacer(minLength: 8)
                    if live {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            let left = max(0, Int(a.deadline.timeIntervalSince(ctx.date).rounded(.up)))
                            Text(String(format: "%d:%02d left", left / 60, left % 60))
                                .font(Font.geist(11).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                    }
                }
                .foregroundStyle(live ? Color.orange : Ink.onVariant)
                Text(a.title).font(Font.geist(14, .semibold)).foregroundStyle(live ? Ink.onSurface : Ink.onVariant)
                    .fixedSize(horizontal: false, vertical: true)
                if !a.detail.isEmpty {
                    // While it waits, all of it shows (the yes covers exactly what is here).
                    Text(a.detail).font(Font.geist(12.5)).lineSpacing(1.5).foregroundStyle(Ink.onVariant)
                        .lineLimit(live ? nil : 3).fixedSize(horizontal: false, vertical: live).textSelection(.enabled)
                }
                if live, let more = a.details, !more.isEmpty {
                    ScrollView {
                        Text(more).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Ink.onSurface)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    .frame(maxHeight: 180)
                    .background(Ink.high.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                if let w = a.warning, live { Text(w).font(Font.geist(11.5)).foregroundStyle(Color.orange) }
                if let r = a.rule { AgentRuleTag(text: r) }
                if live {
                    HStack(spacing: 8) {
                        // No key answers it: only a click (like the dialog, where no key can say yes).
                        Button { store.answer(m.id, yes: false) } label: {
                            Text("Don't allow").font(Font.geist(12.5, .medium)).padding(.horizontal, 12).padding(.vertical, 5)
                                .background(Ink.high, in: Capsule())
                        }
                        .buttonStyle(PressStyle()).foregroundStyle(Ink.onSurface)
                        Button { store.answer(m.id, yes: true) } label: {
                            Text("Allow").font(Font.geist(12.5, .semibold)).padding(.horizontal, 14).padding(.vertical, 5)
                                .background(Ink.accent, in: Capsule())
                        }
                        .buttonStyle(PressStyle()).foregroundStyle(Ink.onAccent)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(live ? Color.orange.opacity(0.5) : Ink.outline.opacity(0.14), lineWidth: 1))
            .frame(maxWidth: 540, alignment: .leading)
            .animation(AgentMotion.arriveOrFade, value: live)
            Spacer(minLength: 40)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(status): \(a.title)")
    }

    /// The first look at an agent: a live orb, one line about the yes, and four tasks to start from (a click fills the field).
    private var empty: some View {
        VStack(spacing: 12) {
            ThinkingOrb(state: .breathing, size: 72, speed: 0.6)
                .frame(width: 84, height: 84)
                .merlinArrival()
            VStack(spacing: 4) {
                Text("Give \(bot.name) a task").font(Font.geist(17, .semibold)).tracking(-0.2).foregroundStyle(Ink.onSurface)
                Text("It asks you before it sends, adds, buys or deletes anything.")
                    .font(Font.geist(12)).foregroundStyle(Ink.onVariant)
            }
            .merlinArrival(index: 1)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(Array(Self.quickStarts.enumerated()), id: \.offset) { i, idea in
                    Button { draft = idea; focused = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: Self.quickSymbols[i]).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(AgentLook.of(bot).color)
                                .frame(width: 22, height: 22)
                                .background(AgentLook.of(bot).color.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(idea).font(Font.geist(12.5)).foregroundStyle(Ink.onSurface).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 8)
                        .background(Ink.container, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Ink.outline.opacity(0.14), lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(LiftTiltButtonStyle(cornerRadius: 11))
                    .merlinArrival(index: i + 2)
                }
            }
            .frame(maxWidth: 540)
            .padding(.top, 6)
            taughtChips
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 96)
    }

    /// Round 13, slice 3: one chip a taught task ("Do Weekly report"); a click fills the field, it doesn't send.
    @ViewBuilder private var taughtChips: some View {
        let taught = store.taught(bot.id)
        if !taught.isEmpty {
            VStack(spacing: 6) {
                Text("Taught tasks").font(Font.geist(11, .semibold)).foregroundStyle(Ink.onVariant)
                FlowChips(items: taught.prefix(8).map(\.name)) { name in
                    Button { draft = "do " + name; focused = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "list.number").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(AgentLook.of(bot).color)
                            Text(name).font(Font.geist(12)).foregroundStyle(Ink.onSurface).lineLimit(1)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Ink.container, in: Capsule())
                        .overlay(Capsule().strokeBorder(Ink.outline.opacity(0.14), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .help("Fill in “do \(name)”")
                    .accessibilityLabel("Fill in “do \(name)”")
                }
            }
            .frame(maxWidth: 540)
            .padding(.top, 4)
            .merlinArrival(index: Self.quickStarts.count + 2)
        }
    }

    static let quickSymbols = ["book.closed.fill", "arrowshape.turn.up.left.fill", "magnifyingglass", "calendar"]

    /// The agent at work: each step so far (done ones ticked), the current one with the orb and the sweep, the time and
    /// the cost, Stop, and the cards it made so far.
    private func thinking(_ job: AgentJobView) -> some View {
        let waiting = job.state == .waiting
        let look = AgentLook.of(bot)
        let lines = (job.steps?.isEmpty == false ? job.steps! : [job.step])
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        if i < lines.count - 1 {
                            HStack(spacing: 8) {
                                AgentStepGlyph(line: line, color: look.color, size: 11).frame(width: 18)
                                Text(line).font(Font.geist(12)).foregroundStyle(Ink.onVariant).lineLimit(1)
                            }
                            .merlinArrival(play: false)
                        } else {
                            HStack(spacing: 8) {
                                ThinkingOrb(state: AgentLook.orbState(job), size: 18, speed: waiting ? 0.4 : 1.0).frame(width: 18)
                                Text(waiting ? (job.origin?.isUnattended == true ? "Waiting for your yes in this chat" : "Waiting for your yes in the dialog") : line)
                                    .font(Font.geist(13, .medium)).foregroundStyle(waiting ? Color.orange : Ink.onSurface).lineLimit(1)
                                    .stepSweep(active: !waiting)
                            }
                            .merlinArrival()
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(job.elapsedText(now: ctx.date) + " · " + job.costText)
                            .font(Font.geist(11).monospacedDigit()).foregroundStyle(Ink.onVariant)
                            .contentTransition(.numericText())
                            .animation(Motion.reduceMotion ? nil : .easeOut(duration: 0.3), value: job.elapsedText(now: ctx.date))
                    }
                    .padding(.leading, 26)
                }
                Spacer(minLength: 12)
                Button { store.stop(bot.id) } label: {
                    Label("Stop", systemImage: "stop.fill").font(Font.geist(12, .medium)).labelStyle(.titleAndIcon)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Ink.high, in: Capsule())
                }
                .buttonStyle(PressStyle())
                .foregroundStyle(Ink.onSurface)
                .help("Stop this task")
                .accessibilityLabel("Stop this task")
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if let cards = job.cards, !cards.isEmpty { cardGrid(cards, play: true) }
        }
        .frame(maxWidth: 540, alignment: .leading)
        .padding(.leading, 34)
    }

    private func composer(_ job: AgentJobView?) -> some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSend = !empty && job == nil
        return HStack(alignment: .bottom, spacing: 8) {
            TextField(job == nil ? "Ask \(bot.name) to…" : "\(bot.name) is working. Wait, or press Stop.", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Font.geist(14))
                .lineLimit(1...5)
                .focused($focused)
                .onSubmit { send() }
                .padding(.vertical, 3)
            Button {
                if send() { sendBursts += 1 }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(canSend ? Ink.onAccent : Ink.onVariant)
                    .frame(width: 28, height: 28)
                    .background(canSend ? Ink.accent : Ink.high, in: Circle())
            }
            .buttonStyle(PressStyle())
            .overlay { Burst(trigger: sendBursts, color: Ink.accent) }
            .disabled(!canSend)
            .help("Send (Return)")
            .accessibilityLabel("Send")
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .background(Ink.container, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .edgeLamp(cornerRadius: 18, focused: focused, lit: focused && !empty)
        .padding(.horizontal, 18).padding(.bottom, 16).padding(.top, 6)
    }

    /// Sends the draft; true when it went (a click then fires the burst; Return doesn't).
    @discardableResult private func send() -> Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, store.runningJob(bot.id) == nil else { return false }
        draft = ""
        store.send(text, to: bot.id)
        return true
    }

    @ViewBuilder private func message(_ m: AgentMessage, play: Bool) -> some View {
        if m.role == .user {
            HStack {
                Spacer(minLength: 120)
                VStack(alignment: .trailing, spacing: 4) {
                    if let r = m.routine {
                        // A task a routine started (not typed now).
                        Label(r, systemImage: "clock").font(Font.geist(10.5)).foregroundStyle(Ink.onVariant).lineLimit(1)
                    }
                    if let from = m.fromAgent {
                        // A question another agent asked (ask_agent): not Merlin's words, so not in the accent bubble.
                        Label("Asked by \(from)", systemImage: "person.2").font(Font.geist(10.5)).foregroundStyle(Ink.onVariant).lineLimit(1)
                    }
                    Text(AttributedString(m.text)).font(Font.geist(14)).lineSpacing(2)
                        .foregroundStyle(m.fromAgent == nil ? Ink.onAccent : Ink.onSurface).textSelection(.enabled)
                        .padding(.horizontal, 13).padding(.vertical, 9)
                        .background(m.fromAgent == nil ? Ink.accent : Ink.high, in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16,
                                                                         bottomTrailingRadius: 4, topTrailingRadius: 16, style: .continuous))
                }
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                AgentMark(bot: bot, job: nil, size: 24).padding(.top, 2)
                    .overlay { Burst(trigger: celebrate == m.id ? 1 : 0, color: AgentLook.of(bot).color) }
                VStack(alignment: .leading, spacing: 8) {
                    if let steps = m.steps, steps.count >= 2 { stepsDisclosure(m.id, steps) }
                    VStack(alignment: .leading, spacing: 5) {
                        WordReveal(text: Self.markdown(AgentAnswerText.shown(m.text)), play: play)
                            .font(Font.geist(14)).lineSpacing(2)
                            .foregroundStyle(Ink.onSurface).textSelection(.enabled)
                        if let footer = footer(m) {
                            Text(footer).font(Font.geist(11).monospacedDigit())
                                .foregroundStyle(m.state == .failed ? Ink.error : Ink.onVariant)
                        }
                    }
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(Ink.container, in: UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 16,
                                                                          bottomTrailingRadius: 16, topTrailingRadius: 16, style: .continuous))
                    if let cards = m.cards, !cards.isEmpty { cardGrid(cards, play: play) }
                    if AgentSelfTaught.offers(m, in: store.messages(bot.id)) { saveAsTask(m) }
                }
                .frame(maxWidth: 540, alignment: .leading)
                Spacer(minLength: 40)
            }
        }
    }

    /// "3 steps": closed at first; a click shows the finished step list with ticks.
    private func stepsDisclosure(_ id: UUID, _ steps: [String]) -> some View {
        let open = openSteps.contains(id)
        let look = AgentLook.of(bot)
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(AgentMotion.arriveOrFade) { if open { openSteps.remove(id) } else { openSteps.insert(id) } }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("\(steps.count) steps").font(Font.geist(11.5, .medium))
                }
                .foregroundStyle(Ink.onVariant)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Ink.container.opacity(0.7), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .help(open ? "Hide the steps" : "Show the steps")
            .accessibilityLabel(open ? "Hide the steps" : "Show the steps")
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, line in
                        HStack(spacing: 8) {
                            AgentStepGlyph(line: line, color: look.color, size: 10).frame(width: 16)
                            Text(line).font(Font.geist(12)).foregroundStyle(Ink.onVariant).lineLimit(1).textSelection(.enabled)
                        }
                        .merlinArrival(index: i)
                    }
                }
                .padding(.leading, 6)
            }
        }
    }

    /// Slice A: "Save as a task": opens the Teach sheet with a draft from this run's steps (built in code). Nothing is
    /// kept until Merlin clicks Save there.
    private func saveAsTask(_ m: AgentMessage) -> some View {
        Button { saveDraft = AgentSelfTaught.draft(m, in: store.messages(bot.id)) } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.badge.plus").font(.system(size: 10, weight: .semibold))
                Text("Save as a task").font(Font.geist(11.5, .medium))
            }
            .foregroundStyle(Ink.onVariant)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Ink.container.opacity(0.7), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .help("Teach these steps as a task you can ask for by name")
        .accessibilityLabel("Save as a task")
    }

    /// The result cards: two columns, each a kind icon on a tinted tile, the title, the subtitle and two lines of detail.
    private func cardGrid(_ cards: [AgentCard], play: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .top), GridItem(.flexible(), alignment: .top)], alignment: .leading, spacing: 8) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { i, c in
                AgentCardView(card: c, open: action(for: c), bot: AgentCardView.askedBot(c, in: store.bots)).merlinArrival(index: i, play: play)
            }
        }
    }

    /// What a click on a card does: a note opens in Merlin; a web page (http or https) or a file that exists opens. Else nothing.
    private func action(for c: AgentCard) -> (() -> Void)? { Self.cardAction(c, pool: pool) }

    static func cardAction(_ c: AgentCard, pool: AgentPool) -> (() -> Void)? {
        if c.kind == "note", let note = c.note, !note.isEmpty { return { pool.open(note: note) } }
        guard let s = c.url, !s.isEmpty else { return nil }
        if let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil {
            return { NSWorkspace.shared.open(u) }
        }
        let path = (s as NSString).expandingTildeInPath
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        return { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }

    /// An agent's answer: bold, italics, code and links read as such; line breaks stay.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    private func footer(_ m: AgentMessage) -> String? {
        var parts: [String] = []
        if let s = m.state, s != .done { parts.append(s.rawValue.capitalized) }
        if let c = m.costUSD { parts.append(String(format: "$%.2f", c)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The Routines list of one agent (the clock button): each routine's task, its time or event, the next run and the
/// last result, with Cancel (Merlin's click: no question, a routine only stops).
private struct RoutinesPanel: View {
    @ObservedObject var schedules: AgentScheduleStore
    let bot: AgentBot
    let close: () -> Void

    var body: some View {
        let list = schedules.of(bot: bot.id)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "clock").font(.system(size: 11, weight: .semibold)).foregroundStyle(AgentLook.of(bot).color)
                Text("Routines").font(Font.geist(13, .semibold)).foregroundStyle(Ink.onSurface)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18)
                        .background(Ink.high, in: Circle())
                }
                .buttonStyle(PressStyle()).foregroundStyle(Ink.onVariant).help("Close")
                .accessibilityLabel("Close")
            }
            if list.isEmpty {
                Text("None yet. Ask \(bot.name) to do a task every day at a time, or when an email arrives. It asks you first.")
                    .font(Font.geist(11.5)).foregroundStyle(Ink.onVariant).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, s in row(s).merlinArrival(index: i, play: false) }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 250)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text("No routine runs from 04:00 to 12:00.").font(Font.geist(10.5)).foregroundStyle(Ink.onVariant)
        }
        .padding(12)
        .frame(width: 320)
        .background(Ink.container, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Ink.outline.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 5)
    }

    private func row(_ s: AgentSchedule) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 8) {
                Text(s.task).font(Font.geist(12.5, .medium)).foregroundStyle(s.active ? Ink.onSurface : Ink.onVariant).lineLimit(2)
                    .help(s.task)
                Spacer(minLength: 4)
                Button { withAnimation(AgentMotion.arriveOrFade) { _ = schedules.cancel(s.id) } } label: {
                    Text(s.active ? "Cancel" : "Remove").font(Font.geist(11, .medium)).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Ink.high, in: Capsule())
                }
                .buttonStyle(PressStyle()).foregroundStyle(Ink.onSurface)
                .help(s.active ? "Stop this routine" : "Remove it from the list")
            }
            Text(s.when.label()).font(Font.geist(11)).foregroundStyle(Ink.onVariant).lineLimit(2)
            Text(Self.status(s)).font(Font.geist(10.5).monospacedDigit()).foregroundStyle(Ink.onVariant.opacity(0.85)).lineLimit(1)
        }
        .padding(9)
        .background(Ink.high.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    /// "Next: Fri 18:00 · Last: Done: 2 emails" (an event routine: "Watching").
    static func status(_ s: AgentSchedule, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE HH:mm"
        var parts: [String] = []
        if !s.active { parts.append("Ran") }
        else if let w = s.waitUntil, w > now { parts.append("Waits until " + f.string(from: w) + " after a failed run") }
        else if s.when.isEvent { parts.append("Watching") }
        else if let n = s.nextRun(now: now, .current) { parts.append(n <= now.addingTimeInterval(60) ? "Next: now (a missed run)" : "Next: " + f.string(from: n)) }
        parts.append("Last: " + (s.lastResult ?? "not run yet"))
        return parts.joined(separator: " · ")
    }
}

/// One result card. With `open` it's a button (lift and tilt); without, a plain card.
/// Round 13, slice 5: an agent's suggested change: the reason, the exact change as a line diff (removed lines red,
/// added lines green, unchanged lines plain; monospaced, all of it shown: the card grows), and Apply / Dismiss. Only
/// Apply's click changes anything (`AgentBots.applySuggestion`); it refuses as out of date if the text changed since.
private struct AgentSuggestionCard: View {
    @ObservedObject var store: AgentBots
    let bot: AgentBot
    let message: UUID
    let suggestion: AgentSuggestion
    @State private var problem: String?
    /// The tick draws only when Apply was clicked in this view (never again when the row comes back).
    @State private var justApplied = false
    @Environment(\.colorScheme) private var scheme

    private var status: (String, String) {
        switch suggestion.status {
        case .open: return ("Suggestion", "sparkles")
        case .applied: return ("Applied", "")
        case .dismissed: return ("Dismissed", "xmark")
        case .outOfDate: return ("Out of date", "clock.arrow.circlepath")
        }
    }

    var body: some View {
        let s = suggestion, open = s.status == .open
        HStack(alignment: .top, spacing: 10) {
            AgentMark(bot: bot, job: nil, size: 24).padding(.top, 2)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    if s.status == .applied { DrawnTick(color: Ink.accent, size: 11, play: justApplied) }
                    else { Image(systemName: status.1).font(.system(size: 10, weight: .semibold)) }
                    Text(status.0).font(Font.geist(11, .medium)).contentTransition(.opacity)
                }
                .foregroundStyle(open ? Ink.accent : Ink.onVariant)
                Text(s.title).font(Font.geist(14, .semibold)).foregroundStyle(open ? Ink.onSurface : Ink.onVariant)
                    .fixedSize(horizontal: false, vertical: true)
                Text(s.reason).font(Font.geist(12.5)).lineSpacing(1.5).foregroundStyle(Ink.onVariant)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let line = AgentSuggest.readLine(web: s.readWeb, personal: s.readPrivate) {
                    Text(line).font(Font.geist(11.5)).foregroundStyle(Color.orange)
                }
                diffView(s)
                if s.status == .outOfDate || problem != nil {
                    Text(s.status == .outOfDate ? AgentSuggest.outOfDateLine : problem ?? "").font(Font.geist(11.5)).foregroundStyle(Ink.onVariant)
                        .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -3)))
                }
                if open {
                    HStack(spacing: 8) {
                        // No key answers it: only a click.
                        Button { withAnimation(AgentMotion.arriveOrFade) { store.dismissSuggestion(message, bot: bot.id) } } label: {
                            Text("Dismiss").font(Font.geist(12.5, .medium)).padding(.horizontal, 12).padding(.vertical, 5)
                                .background(Ink.high, in: Capsule())
                        }
                        .buttonStyle(PressStyle()).foregroundStyle(Ink.onSurface)
                        Button { withAnimation(AgentMotion.arriveOrFade) { problem = store.applySuggestion(message, bot: bot.id); justApplied = problem == nil } } label: {
                            Text("Apply").font(Font.geist(12.5, .semibold)).padding(.horizontal, 14).padding(.vertical, 5)
                                .background(Ink.accent, in: Capsule()).foregroundStyle(Ink.onAccent)
                        }
                        .buttonStyle(LiftTiltButtonStyle(cornerRadius: 14))
                    }
                    .padding(.top, 2)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(open ? Ink.accent.opacity(0.35) : Ink.outline.opacity(0.14), lineWidth: 1))
            .frame(maxWidth: 540, alignment: .leading)
            .animation(AgentMotion.arriveOrFade, value: s.status)
            Spacer(minLength: 40)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(status.0): \(s.title)")
    }

    /// The diff: every line once, all of it shown (the card grows; no scroll area).
    private func diffView(_ s: AgentSuggestion) -> some View {
        let dark = scheme == .dark
        let red = Color(red: 0.86, green: 0.2, blue: 0.2), green = Color(red: 0.15, green: 0.62, blue: 0.3)
        // Repair 3, finding 5: no scroll area and no height cap: the card grows to show the full new text.
        return VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(s.diff.enumerated()), id: \.offset) { _, line in
                    let mark = line.kind == .removed ? "−" : (line.kind == .added ? "+" : " ")
                    let tint: Color = line.kind == .removed ? red : (line.kind == .added ? green : .clear)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(mark).foregroundStyle(line.kind == .same ? Ink.onVariant : tint)
                        Text(line.text.isEmpty ? " " : line.text)
                            .foregroundStyle(line.kind == .same ? Ink.onVariant : Ink.onSurface)
                            .strikethrough(line.kind == .removed, color: tint.opacity(0.5))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(tint.opacity(line.kind == .same ? 0 : (dark ? 0.22 : 0.12)))
                    .accessibilityLabel((line.kind == .removed ? "Removed: " : (line.kind == .added ? "Added: " : "")) + line.text)
                }
            }
        .padding(.vertical, 4)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .background(Ink.high.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct AgentCardView: View {
    let card: AgentCard
    let open: (() -> Void)?
    /// For an "Asked <agent>" card: that agent, so the card shows its picture (`askedBot`).
    var bot: AgentBot? = nil
    @Environment(\.agentPhotos) private var photos

    /// The agent of an "Asked <name>" card, by the id the card saved (`AgentCard.agentID`), if it still exists. An
    /// older card with no id gets nil (the plain symbol): a name may now belong to another agent.
    static func askedBot(_ card: AgentCard, in bots: [AgentBot]) -> AgentBot? {
        guard card.kind == "agent", let id = card.agentID else { return nil }
        return bots.first { $0.id == id }
    }

    static func style(_ kind: String) -> (symbol: String, color: Color) {
        let p = AgentLook.palette
        switch kind {
        case "email": return ("envelope.fill", p[0])
        case "event": return ("calendar", p[4])
        case "note": return ("note.text", p[2])
        case "message": return ("bubble.left.fill", p[5])
        case "file": return ("doc.fill", p[3])
        case "link": return ("link", p[1])
        case "contact": return ("person.crop.circle.fill", p[3])
        case "reminder": return ("checklist", p[2])
        case "agent": return ("person.2.fill", p[1])
        default: return ("square.fill", p[0])
        }
    }

    var body: some View {
        if let open {
            Button(action: open) { face }
                .buttonStyle(LiftTiltButtonStyle(cornerRadius: 12))
                .help(card.kind == "note" ? "Open the note" : "Open")
                .accessibilityLabel(card.kind == "note" ? "Open the note" : "Open")
        } else {
            face
        }
    }

    private var face: some View {
        let s = Self.style(card.kind)
        return HStack(alignment: .top, spacing: 10) {
            if let bot {
                AgentAvatar(look: bot.avatar, size: 28, photo: photos.photo(bot.id))
            } else {
                Image(systemName: s.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(s.color)
                    .frame(width: 28, height: 28)
                    .background(s.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title).font(Font.geist(12.5, .semibold)).foregroundStyle(Ink.onSurface).lineLimit(1)
                if !card.subtitle.isEmpty {
                    Text(card.subtitle).font(Font.geist(11)).foregroundStyle(Ink.onVariant).lineLimit(1)
                }
                if !card.detail.isEmpty {
                    Text(card.detail).font(Font.geist(11.5)).foregroundStyle(Ink.onSurface.opacity(0.78)).lineLimit(2)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Ink.container, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Ink.outline.opacity(0.16), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Repair 3a: what the sheet's Save or Create did, and what the sheet does next.
enum AgentSheetSave: Equatable {
    case saved, refused, photoNotSaved(AgentPhotoImage.Failure)

    /// Saved: the sheet closes. Refused: the sheet's problem line. A picture that did not save: the sheet stays open
    /// with the picture's line.
    var outcome: (dismiss: Bool, problem: Bool, photoProblem: AgentPhotoImage.Failure?) {
        switch self {
        case .saved: return (true, false, nil)
        case .refused: return (false, true, nil)
        case .photoNotSaved(let f): return (false, false, f)
        }
    }
}

private struct AgentEditSheet: View {
    let title: String
    let bot: AgentBot?
    /// The store of an agent being edited: its memory shows in the sheet. Nil for a new agent.
    var store: AgentBots? = nil
    /// (name, role, model, effort (nil: Automatic), rules text, picture, own picture) → saved? (false: the name is
    /// empty or in use, or the rules are too long).
    let save: (String, String, String, String?, String, AgentAvatarLook, AgentPhotoEdit) -> AgentSheetSave
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var role = ""
    @State private var model = "sonnet"
    @State private var effort: String?
    @State private var rules = ""
    /// The picture: the agent's own, or for a new agent a fresh one (saved with Create).
    @State private var look: AgentAvatarLook
    /// Slice 3: the user's own picture as chosen in this sheet; written only by Save or Create.
    @State private var photo: AgentPhotoEdit = .unchanged
    @State private var photoProblem: AgentPhotoImage.Failure?
    /// Repair 3a: the picture step runs off the main thread; Save waits for it, and only the latest Choose counts.
    @State private var preparing = false
    @State private var chooseCount = 0
    @State private var problem = false
    /// The open list (nil: none) and its highlighted row.
    @State private var open: AgentSheetList?
    @State private var highlight = 0
    @FocusState private var focus: AgentSheetList?
    @Environment(\.colorScheme) private var scheme

    /// `openList`: a still picture's open list (off screen only); the window always starts closed.
    /// `photoProblem`: a still picture's picture line (off screen only).
    init(title: String, bot: AgentBot?, store: AgentBots? = nil, openList: AgentSheetList? = nil, photoProblem: AgentPhotoImage.Failure? = nil,
         save: @escaping (String, String, String, String?, String, AgentAvatarLook, AgentPhotoEdit) -> AgentSheetSave) {
        self.title = title
        self.bot = bot
        self.store = store
        self.save = save
        _name = State(initialValue: bot?.name ?? "")
        _role = State(initialValue: bot?.role ?? "")
        let m = bot?.model ?? "sonnet"
        _model = State(initialValue: m)
        _effort = State(initialValue: bot?.effort)
        _look = State(initialValue: bot?.avatar ?? AgentAvatarLook.derived(from: UUID()))
        _open = State(initialValue: openList)
        _photoProblem = State(initialValue: photoProblem)
        _highlight = State(initialValue: openList.map { AgentSheetList.selectedIndex($0, model: m, effort: bot?.effort) } ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Font.geist(16, .semibold))
            AgentLookEditor(look: $look, photo: shownPhoto, choosePhoto: choosePhoto, removePhoto: {
                withAnimation(Motion.animation(.easeOut(duration: 0.16))) { photo = .removed; photoProblem = nil }
                chooseCount += 1; preparing = false
            })
            if let photoProblem {
                Text(photoProblem.line).font(Font.geist(12)).foregroundStyle(Ink.error)
            }
            TextField("Name (for example: Physics tutor)", text: $name).textFieldStyle(.roundedBorder)
                .disabled(bot?.name == AgentBot.defaultName)
            TextField("Role, optional (for example: explains physics step by step)", text: $role).textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 8) {
                trigger(.model, value: AgentBot.modelTitle(model), detail: Self.detail(AgentBot.modelHelp(model)))
                trigger(.effort, value: effort == nil ? "Automatic" : AgentBot.effortTitle(effort, model: model),
                        detail: effort == nil ? AgentBot.autoEffort(model).capitalized : nil)
            }
            AgentRulesField(text: $rules)
            if let bot, let store {
                AgentMemorySection(store: store, bot: bot.id)
                AgentTaughtSection(store: store, bot: bot.id)
            }
            if problem {
                Text(AgentSuggest.sheetProblemLine(role: role, rules: rules, old: bot)).font(Font.geist(12)).foregroundStyle(Ink.error)
            }
            HStack {
                Spacer()
                // While a list is open, Return and Escape belong to the list.
                Button("Cancel") { dismiss() }.keyboardShortcut(open == nil ? .cancelAction : nil)
                Button(bot == nil ? "Create" : "Save") {
                    let o = save(name, role, model, effort, rules, look, photo).outcome
                    problem = o.problem
                    if let f = o.photoProblem { photoProblem = f }
                    if o.dismiss { dismiss() }
                }
                .keyboardShortcut(open == nil ? .defaultAction : nil)
                .disabled(preparing)
            }
        }
        // Round 16, slice 4: while a list is open, only the list and the close layer take clicks. The fields under the
        // list (the Rules box is a text view, which can take a click through an overlay) take none.
        .allowsHitTesting(open == nil)
        .padding(20)
        .frame(width: 420)
        .overlayPreferenceValue(AgentSheetAnchors.self) { anchors in
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    if let open, let a = anchors[open] {
                        let r = proxy[a]
                        // A click anywhere else closes the list.
                        Color.clear.contentShape(Rectangle()).onTapGesture { close() }.accessibilityHidden(true)
                        list(open)
                            .frame(width: r.width)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .offset(x: r.minX, y: r.maxY + 4)
                            .transition(AgentEditSheet.listTransition)
                            .zIndex(1)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .allowsHitTesting(open != nil)
            }
        }
        .onKeyPress(phases: .down) { press in key(press) }
        .onAppear {
            rules = bot.flatMap { b in store?.rules(b.id) ?? b.rules }?.joined(separator: "\n") ?? ""
        }
    }

    /// "careful, for most tasks" from "Sonnet: careful, for most tasks".
    /// The picture the sheet shows: the one chosen here, none (removed), or the agent's saved one.
    private var shownPhoto: NSImage? { photo.shown(saved: bot.flatMap { b in store?.photo(b.id) }) }

    /// "Choose picture…": the open panel (never in tests or still pictures), then the picture step off the main thread.
    /// A refusal shows a line and keeps what was there. The prepared bytes are what Save writes (no second decode).
    private func choosePhoto() {
        guard let url = AgentPhotoPicker.choose() else { return }
        chooseCount += 1
        let mine = chooseCount
        preparing = true
        AgentPhotoImage.prepareInBackground(fileAt: url) { result in
            // A later Choose or Remove wins; a closed sheet's answer changes nothing on disk.
            guard mine == chooseCount else { return }
            preparing = false
            switch result {
            case .success(let png):
                guard let image = NSImage(data: png) else { photoProblem = .notAPicture; return }
                photo = .set(png, image)
                photoProblem = nil
            case .failure(let f):
                photoProblem = f
            }
        }
    }

    private static func detail(_ help: String) -> String {
        help.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? help
    }

    /// Short (≤ 0.15 s), ease-out, no bounce; a fade only under Reduce Motion.
    private static var listTransition: AnyTransition {
        Motion.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }

    /// The label and the button that shows the value; a click opens its list under it.
    private func trigger(_ which: AgentSheetList, value: String, detail: String?) -> some View {
        let isOpen = open == which
        return HStack(spacing: 10) {
            Text(which.label).font(Font.geist(12, .semibold)).foregroundStyle(Ink.onSurface)
                .frame(width: 44, alignment: .leading)
            HStack(spacing: 6) {
                Text(value).font(Font.geist(12.5, .medium)).foregroundStyle(Ink.onSurface)
                if let detail {
                    Text(detail).font(Font.geist(12.5)).foregroundStyle(Ink.onVariant).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Ink.onVariant)
                    .rotationEffect(.degrees(isOpen && !Motion.reduceMotion ? 180 : 0))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isOpen || focus == which ? Ink.outline.opacity(0.45) : Ink.outline.opacity(0.18), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .anchorPreference(key: AgentSheetAnchors.self, value: .bounds) { [which: $0] }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: which)
            .onTapGesture { isOpen ? close() : show(which, byKey: false) }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(which.label)
            .accessibilityValue(detail.map { "\(value), \($0)" } ?? value)
            .accessibilityHint(isOpen ? "Closes the list" : "Opens the list")
            .accessibilityAction { isOpen ? close() : show(which, byKey: true) }
        }
    }

    /// The open list: each row a button with its full words, a check mark on the chosen one.
    private func list(_ which: AgentSheetList) -> some View {
        let rows = which.rows(model: model)
        let chosen = AgentSheetList.selectedIndex(which, model: model, effort: effort)
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                Button { pick(which, i, byKey: false) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.onSurface)
                            .opacity(i == chosen ? 1 : 0)
                            .frame(width: 12)
                        Text("\(Text(row.title).foregroundStyle(Ink.onSurface).font(Font.geist(12.5, .medium)))\(Text(row.detail).foregroundStyle(Ink.onVariant).font(Font.geist(12.5)))")
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(i == highlight ? Ink.high : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { if $0 { highlight = i } }
                .accessibilityLabel(row.title + row.detail)
                .accessibilityAddTraits(i == chosen ? .isSelected : [])
            }
        }
        .padding(4)
        // Light: a white surface over the grey fields (as a macOS menu); dark: the raised surface.
        .background(scheme == .dark ? Ink.container : Ink.side, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Ink.outline.opacity(0.3), lineWidth: 1))
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.12), radius: 12, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(which.label + " choices")
    }

    /// A click opens with a short fade; a key opens at once (no animation on a keyboard action).
    private func show(_ which: AgentSheetList, byKey: Bool) {
        highlight = AgentSheetList.selectedIndex(which, model: model, effort: effort)
        focus = which
        withAnimation(byKey || Motion.still ? nil : .easeOut(duration: 0.15)) { open = which }
    }

    private func close(byKey: Bool = false) {
        withAnimation(byKey || Motion.still ? nil : .easeOut(duration: 0.12)) { open = nil }
    }

    private func pick(_ which: AgentSheetList, _ index: Int, byKey: Bool) {
        switch which {
        case .model: model = AgentBot.models[index] // an Automatic effort follows the model by itself
        case .effort: effort = index == 0 ? nil : AgentBot.efforts[index - 1]
        }
        close(byKey: byKey)
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard let open else {
            // A focused button opens its list with Space, Return or Down.
            guard let f = focus, [.space, .return, .downArrow].contains(press.key) else { return .ignored }
            show(f, byKey: true)
            return .handled
        }
        switch AgentSheetList.keyAction(press.key) {
        case .move(let d): highlight = AgentSheetList.step(highlight, by: d, count: open.rows(model: model).count)
        case .pick: pick(open, highlight, byKey: true); focus = open
        case .close: close(byKey: true); focus = open
        case .none: return .ignored
        }
        return .handled
    }
}

/// The sheet's two lists: Model and Effort (their rows, and what the keys do). Pure, so the tests can read them.
enum AgentSheetList: Hashable {
    case model, effort

    var label: String { self == .model ? "Model" : "Effort" }

    /// (title, detail): "Opus" + ": deepest, for hard tasks"; "Automatic" + " · Medium" (the level for this model).
    func rows(model: String) -> [(title: String, detail: String)] {
        switch self {
        case .model:
            return AgentBot.models.map { m in
                let help = AgentBot.modelHelp(m)
                let title = AgentBot.modelTitle(m)
                return (title, String(help.dropFirst(title.count)))
            }
        case .effort:
            return [("Automatic", " · " + AgentBot.autoEffort(model).capitalized)] + AgentBot.efforts.map { ($0.capitalized, "") }
        }
    }

    static func selectedIndex(_ list: AgentSheetList, model: String, effort: String?) -> Int {
        switch list {
        case .model: return AgentBot.models.firstIndex(of: model) ?? 1
        case .effort: return effort.flatMap { AgentBot.efforts.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        }
    }

    enum KeyAction: Equatable { case move(Int), pick, close, none }

    static func keyAction(_ key: KeyEquivalent) -> KeyAction {
        switch key {
        case .upArrow: return .move(-1)
        case .downArrow: return .move(1)
        case .return, .space: return .pick
        case .escape: return .close
        default: return .none
        }
    }

    /// Up and Down stop at the ends (no wrap).
    static func step(_ index: Int, by delta: Int, count: Int) -> Int { min(max(index + delta, 0), max(count - 1, 0)) }
}

/// Where each list's button is in the sheet (the open list draws under it, above the rest of the sheet).
private struct AgentSheetAnchors: PreferenceKey {
    static var defaultValue: [AgentSheetList: Anchor<CGRect>] = [:]
    static func reduce(value: inout [AgentSheetList: Anchor<CGRect>], nextValue: () -> [AgentSheetList: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The edit sheet's "Memory" part: the facts the user asked this agent to keep, each with a delete button.
private struct AgentMemorySection: View {
    @ObservedObject var store: AgentBots
    let bot: UUID

    var body: some View {
        let facts = store.facts(bot)
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory").font(Font.geist(12, .semibold)).foregroundStyle(Ink.onSurface)
            if facts.isEmpty {
                Text("None yet").font(Font.geist(11)).foregroundStyle(Ink.onVariant)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(facts) { f in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(f.text).font(Font.geist(12)).foregroundStyle(Ink.onSurface)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                Spacer(minLength: 4)
                                Button { store.forget(f.id, bot: bot) } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.onVariant)
                                }
                                .buttonStyle(.borderless)
                                .help("Forget this")
                                .accessibilityLabel("Forget: \(f.text)")
                            }
                        }
                    }
                }
                .frame(maxHeight: 140)
            }
        }
    }
}

/// Round 13, slice 3: the edit sheet's "Taught" part: each task Merlin taught (name, step count, Edit, Delete) and
/// Teach. Only this sheet writes taught tasks.
private struct AgentTaughtSection: View {
    @ObservedObject var store: AgentBots
    let bot: UUID
    @State private var editing: AgentTaughtDraft?

    var body: some View {
        let list = store.taught(bot)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Taught").font(Font.geist(12, .semibold)).foregroundStyle(Ink.onSurface)
                Spacer()
                Button("Teach") { editing = AgentTaughtDraft(task: nil) }
                    .controlSize(.small)
                    .disabled(list.count >= AgentTaughtRules.maxTasks)
                    .help("Write a task's steps once; then say its name")
            }
            if list.isEmpty {
                Text("None yet").font(Font.geist(11)).foregroundStyle(Ink.onVariant)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(list) { t in
                            HStack(spacing: 8) {
                                Text(t.name).font(Font.geist(12)).foregroundStyle(Ink.onSurface).lineLimit(1)
                                Text(t.steps.count == 1 ? "1 step" : "\(t.steps.count) steps").font(Font.geist(11)).foregroundStyle(Ink.onVariant)
                                Spacer(minLength: 4)
                                Button("Edit") { editing = AgentTaughtDraft(task: t) }.buttonStyle(.borderless).font(Font.geist(11))
                                Button { withAnimation(AgentMotion.arriveOrFade) { store.unteach(t.id, bot: bot) } } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.onVariant)
                                }
                                .buttonStyle(.borderless)
                                .help("Delete this taught task")
                                .accessibilityLabel("Delete: \(t.name)")
                            }
                            .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -4)))
                        }
                    }
                    .animation(AgentMotion.arriveOrFade, value: list.map(\.id))
                }
                .frame(maxHeight: 120)
            }
        }
        .sheet(item: $editing) { d in AgentTeachSheet(store: store, bot: bot, task: d.task) }
    }
}

/// Which taught task the Teach sheet edits (nil task: a new one).
private struct AgentTaughtDraft: Identifiable {
    let id = UUID()
    let task: AgentTaught?
}

/// The compact Teach sheet: Merlin types the name and the steps (one a line). Save checks every rule (length, a name
/// in use, a secret) and shows the reason in one plain line.
struct AgentTeachSheet: View {
    @ObservedObject var store: AgentBots
    let bot: UUID
    let task: AgentTaught?
    /// Slice A: a "Save as a task" draft (a new task; every step shown, nothing kept until Save).
    var draft: AgentSelfTaught.Draft? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var steps = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(draft != nil ? "Save as a task" : (task == nil ? "Teach a task" : "Edit \(task?.name ?? "")")).font(Font.geist(15, .semibold))
            if let draft {
                // Slice A: the steps came from a run (a web page or a mail it read can plant words in them).
                Text(draft.privateData ? "This task read private data. Check each step before you save: the steps guide later tasks."
                                       : "Made from this task's steps. Check each one before you save: the steps guide later tasks.")
                    .font(Font.geist(11.5)).foregroundStyle(draft.privateData ? Color.orange : Ink.onVariant)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name (for example: Weekly report)", text: $name).textFieldStyle(.roundedBorder)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $steps).accessibilityLabel("Steps")
                    .font(Font.geist(12.5))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                if steps.isEmpty {
                    Text("One step on each line, for example:\nOpen my Physics note\nList what is due this week")
                        .font(Font.geist(12.5)).foregroundStyle(Ink.onVariant.opacity(0.7))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: editorHeight)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Ink.outline.opacity(0.18), lineWidth: 1))
            Text("Up to \(AgentTaughtRules.maxSteps) steps. The steps are a guide: the agent still asks before it sends, adds or clicks. No passwords or codes.")
                .font(Font.geist(11)).foregroundStyle(Ink.onVariant)
            if let problem {
                Text(problem).font(Font.geist(12)).foregroundStyle(Ink.error)
                    .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -3)))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let why = store.teach(name: name, steps: steps, bot: bot, editing: task?.id)
                    withAnimation(AgentMotion.arriveOrFade) { problem = why }
                    if why == nil {
                        if let m = draft?.message { store.markTaskSaved(message: m, bot: bot) }
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 400)
        .onAppear {
            name = draft?.name ?? task?.name ?? ""
            steps = draft?.steps.joined(separator: "\n") ?? task?.steps.joined(separator: "\n") ?? ""
        }
    }

    /// Slice A: a draft's editor grows with its text so every step shows at once (about 52 characters a line at this
    /// width); a typed task keeps the compact 150.
    private var editorHeight: CGFloat {
        guard draft != nil else { return 150 }
        return Self.draftEditorHeight(steps)
    }

    static func draftEditorHeight(_ text: String) -> CGFloat {
        let lines = AgentTaughtRules.steps(from: text).reduce(0) { $0 + max(1, Int((Double($1.count) / 52).rounded(.up))) }
        return min(max(150, CGFloat(lines) * 17 + 16), 560)
    }
}

/// Chips in rows that wrap (the taught tasks of the empty chat).
private struct FlowChips<Content: View>: View {
    let items: [String]
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        FlowLayout(spacing: 6) { ForEach(items, id: \.self) { content($0) } }
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? 540, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX + (bounds.width - row.width) / 2
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var cur: [Int] = [], w: CGFloat = 0, h: CGFloat = 0
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified)
            if !cur.isEmpty && w + spacing + s.width > width {
                rows.append((cur, w, h)); cur = []; w = 0; h = 0
            }
            w += (cur.isEmpty ? 0 : spacing) + s.width
            h = max(h, s.height)
            cur.append(i)
        }
        if !cur.isEmpty { rows.append((cur, w, h)) }
        return rows
    }
}

extension AgentsWindow {
    /// Repair 3, finding 5 (tests): the suggestion card's height, drawn off screen at a fixed width.
    static func suggestionCardHeight(store: AgentBots, bot: AgentBot, message: UUID, suggestion: AgentSuggestion, width: CGFloat = 600) -> CGFloat {
        let host = NSHostingView(rootView: AgentSuggestionCard(store: store, bot: bot, message: message, suggestion: suggestion).frame(width: width))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    /// `Merlin --agentsshot <png>`: the window drawn off screen with sample agents (for review pictures). Writes three
    /// pictures: <png> (an agent at work, with its chat), <png>-empty.png (a new agent) and <png>-dark.png.
    /// The Teach sheet and the Taught list, drawn side by side (a sheet can't show in an off-screen window).
    private static func drawTeach(store: AgentBots, bot: AgentBot, dark: Bool = false, rules: Bool = false,
                                  draft: AgentSelfTaught.Draft? = nil, to out: URL) {
        let size = rules ? NSSize(width: 460, height: 700) : (draft != nil ? NSSize(width: 440, height: 820) : NSSize(width: 860, height: 380))
        let view = ThemedRoot {
            HStack(alignment: .top, spacing: 20) {
                if let draft {
                    // Slice A: "Save as a task": the sheet with a draft from a run's steps, every step shown.
                    AgentTeachSheet(store: store, bot: bot.id, task: nil, draft: draft)
                } else if rules {
                    // Round 13, slice 4: the edit sheet with its Rules field.
                    AgentEditSheet(title: "Edit \(bot.name)", bot: store.bots.first { $0.id == bot.id } ?? bot, store: store) { _, _, _, _, _, _, _ in .saved }
                } else {
                    AgentTaughtSection(store: store, bot: bot.id).padding(20).frame(width: 400)
                    AgentTeachSheet(store: store, bot: bot.id, task: store.taught(bot.id).first)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor)) // a sheet's own background (the picture has no window)
        }.frame(width: size.width, height: size.height)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
        }
        print("AGENTSSHOT \(out.path)")
    }

    /// The New sheet (bot nil) or the Edit sheet, drawn alone at its own size, with a list open or closed (the
    /// `openList` start state exists only for these pictures).
    /// Round 16, slice 4: a note's editor (heading, a table, a list) drawn off screen at the note window's width.
    /// Repair 4a: `text` and `width` are for the small-table and wider-note pictures.
    static let smallTableSample = "| Name | Qty | Note |\n|---|---|---|\n| apple | 3 | red |\n| ёлка | дом | кот |\n| 🍎 | 12 | sweet |\n| plum | 7 | ripe |"
    @MainActor private static func drawNote(dark: Bool, wide: Bool = false, text: String? = nil, width: CGFloat = 570, height: CGFloat = 330, to out: URL) {
        let (scroll, tv) = NoteTextView.make()
        tv.load(text ?? (wide ? MarkdownTable.economicsSample : "# Forces\nNewton's laws in one table:\n\n| Law | Says | Example |\n|---|---|---|\n| First | No force, no change | A puck on ice |\n"
                + "| Second | F = ma | Pushing a trolley |\n| Third | Equal and opposite | A rocket |\n| Четвёртый | Слова | Кот 😀 |\n\n- [ ] Do questions 1 to 6\n- [x] Read chapter 4"))
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        let size = NSSize(width: width, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        scroll.drawsBackground = true
        scroll.backgroundColor = Theme.canvas.ns
        scroll.frame = NSRect(origin: .zero, size: size)
        window.contentView = scroll
        tv.frame = NSRect(origin: .zero, size: size)
        tv.restyle()
        scroll.layoutSubtreeIfNeeded()
        if let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
            scroll.cacheDisplay(in: scroll.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
        }
        print("AGENTSSHOT \(out.path)")
    }

    /// Round 16, slice 4 (tests): does a click in the middle of the Rules box reach its text view when the Effort list is
    /// open, and when no list is open? Drawn off screen, at the sheet's width.
    @MainActor static func rulesBoxTakesClick(listOpen: Bool) -> Bool {
        let view = ThemedRoot {
            AgentEditSheet(title: "New agent", bot: nil, openList: listOpen ? .effort : nil) { _, _, _, _, _, _, _ in .saved }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        let size = NSSize(width: 420, height: 620)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        func textViews(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(textViews) }
        guard let rules = textViews(host).first else { return false }
        let inHost = rules.convert(NSPoint(x: rules.bounds.midX, y: min(rules.bounds.midY, 20)), to: host)
        guard let hit = host.hitTest(host.superview.map { $0.convert(inHost, from: host) } ?? inHost) else { return false }
        return hit === rules || hit.isDescendant(of: rules)
    }

    private static func drawSheet(store: AgentBots, bot: AgentBot?, dark: Bool, open: AgentSheetList?,
                                  photoProblem: AgentPhotoImage.Failure? = nil, to out: URL) {
        let view = ThemedRoot {
            Group {
                if let bot {
                    AgentEditSheet(title: "Edit \(bot.name)", bot: store.bots.first { $0.id == bot.id } ?? bot, store: store,
                                   openList: open, photoProblem: photoProblem) { _, _, _, _, _, _, _ in .saved }
                } else {
                    AgentEditSheet(title: "New agent", bot: nil, openList: open) { _, _, _, _, _, _, _ in .saved }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor)) // a sheet's own background (the picture has no window)
        }
        let probe = NSHostingView(rootView: view.frame(width: 420))
        let height = ceil(max(probe.fittingSize.height, 200))
        let size = NSSize(width: 420, height: height)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
        }
        print("AGENTSSHOT \(out.path)")
    }

    /// Repair 6 (a hang found in the first live test): the chat, off screen at the window's size, with a 300-word answer
    /// taller than the window, then a new message and a working job, as after a send. The main run loop must come back:
    /// (settled, the longest single turn of the run loop in ms). A watchdog thread ends the process if it never does.
    static func chatSettleCheck(seconds: TimeInterval = 3) -> (settled: Bool, worstMs: Int) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("merlin-agents-settle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let d = UserDefaults(suiteName: "merlin.agents.settle")!
        d.removePersistentDomain(forName: "merlin.agents.settle")
        let pool = AgentPool(makeTools: { _ in nil }, saveNote: { _, _ in "" }, report: { _ in }, spend: AgentSpend(defaults: d), store: d)
        let store = AgentBots(pool: pool, folder: dir)
        guard let m = store.defaultBot else { return (false, -1) }
        let wasStill = Motion.still, wasOpen = debugOpen
        Motion.still = false
        debugOpen = true
        defer { Motion.still = wasStill; debugOpen = wasOpen }
        let words = (1...300).map { i in i % 37 == 0 ? "**sky**" : (i % 11 == 0 ? "scattering," : "light") }.joined(separator: " ")
        let host = NSHostingView(rootView: ThemedRoot { AgentsView(store: store, pool: pool, selected: m.id) }.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        // A real window with a display cycle, but invisible and far off screen (borderless: never moved onto a screen).
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            if done.wait(timeout: .now() + seconds * 6 + 10) == .timedOut {
                print("FAIL agents chat: the main run loop never came back (a layout loop)")
                exit(3)
            }
        }
        var worst = 0.0
        func pump(_ total: TimeInterval) {
            let end = Date().addingTimeInterval(total)
            while Date() < end {
                let t0 = Date()
                RunLoop.main.run(until: t0.addingTimeInterval(0.02))
                worst = max(worst, Date().timeIntervalSince(t0) - 0.02)
            }
        }
        func working(_ step: String) {
            var work = AgentPool.fixtures[0]
            work.botID = m.id
            work.step = step
            work.steps = []
            pool.debugShow([work])
        }
        host.layoutSubtreeIfNeeded()
        pump(0.5)
        // 1. The first task: Merlin's message and a working job; then the long answer arrives (it plays its reveal).
        store.debugAppend(.user, "Explain in about 300 words why the sky is blue. Use no tools.", to: m.id)
        working("Thinking")
        pump(seconds / 2)
        pool.debugShow([])
        store.debugAppend(.agent, words + "\n\n" + words.prefix(400), cost: 0.08, to: m.id)
        pump(seconds)
        // 2. The send under the long answer: Merlin's message, then a job that is starting.
        store.debugAppend(.user, "remember my locker is 4829", to: m.id)
        working("Starting")
        worst = 0
        pump(seconds)
        done.signal()
        return (true, Int(worst * 1000))
    }

    /// Round 16, slice 1: a sheet of pictures. Each row shows every choice of one part; the 28 pt rows are also drawn
    /// three times larger, pixel for pixel at 2x, to check them at list size.
    @MainActor private static func drawAvatars(dark: Bool, to out: URL) {
        typealias L = AgentAvatarLook
        let colours = L.Colour.allCases
        let shapes = L.Shape.allCases.enumerated().map { i, v in L(shape: v, colour: colours[i % 8], eyes: .dots, accessory: .none) }
        let eyes = L.Eyes.allCases.enumerated().map { i, v in L(shape: .round, colour: colours[(i + 2) % 8], eyes: v, accessory: .none) }
        let acc = L.Accessory.allCases.enumerated().map { i, v in L(shape: L.Shape.allCases[i % 7], colour: colours[(i + 4) % 8], eyes: L.Eyes.allCases[i % 6], accessory: v) }
        let tints = colours.map { L(shape: .round, colour: $0, eyes: .dots, accessory: .none) }
        // Repair 1: the seventh shape (Peak) with every accessory, so each one is seen to sit on it.
        let peaks = L.Accessory.allCases.enumerated().map { i, v in L(shape: .peak, colour: colours[(i + 1) % 8], eyes: L.Eyes.allCases[i % 6], accessory: v) }
        func enlarged(_ l: L) -> some View {
            let r = ImageRenderer(content: AgentAvatar(look: l, size: 28).environment(\.colorScheme, dark ? .dark : .light))
            r.scale = 2
            return Image(nsImage: r.nsImage ?? NSImage()).interpolation(.none).resizable().frame(width: 84, height: 84)
        }
        func line(_ looks: [L], size: CGFloat) -> some View {
            HStack(spacing: size < 40 ? 14 : 18) { ForEach(Array(looks.enumerated()), id: \.offset) { _, l in AgentAvatar(look: l, size: size) } }
        }
        let view = ThemedRoot {
            VStack(alignment: .leading, spacing: 14) {
                line(shapes, size: 28); line(eyes, size: 28); line(acc, size: 28); line(tints, size: 28)
                // Round 17: the roster's other size (32 pt).
                line(shapes, size: 32); line(eyes, size: 32); line(acc, size: 32)
                HStack(spacing: 6) { ForEach(Array((shapes + acc.suffix(3)).enumerated()), id: \.offset) { _, l in enlarged(l) } }
                HStack(spacing: 6) { ForEach(Array((eyes + acc.prefix(4)).enumerated()), id: \.offset) { _, l in enlarged(l) } }
                line(shapes, size: 96); line(acc, size: 96); line(eyes, size: 96)
                line(peaks, size: 28); line(peaks, size: 64)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Ink.surface)
        }
        snap(view, size: NSSize(width: 900, height: 1110), dark: dark, to: out)
    }

    /// Round 16, slice 2: each state's still frame (Reduce Motion and pictures), one row per state, at 96 pt and at
    /// list size (28 pt, also enlarged 3x pixel for pixel), over looks that cover every eye style.
    @MainActor private static func drawAvatarStates(dark: Bool, to out: URL) {
        typealias L = AgentAvatarLook
        let looks = L.Eyes.allCases.enumerated().map { i, e in
            L(shape: L.Shape.allCases[(i * 3) % 7], colour: L.Colour.allCases[(i * 3 + 1) % 8], eyes: e, accessory: L.Accessory.allCases[(i * 2 + 1) % 7])
        }
        func enlarged(_ l: L, _ s: AgentAvatarState) -> some View {
            let r = ImageRenderer(content: AgentLiveAvatar(look: l, state: s, size: 28).environment(\.colorScheme, dark ? .dark : .light))
            r.scale = 2
            return Image(nsImage: r.nsImage ?? NSImage()).interpolation(.none).resizable().frame(width: 84, height: 84)
        }
        let view = ThemedRoot {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(AgentAvatarState.allCases, id: \.self) { s in
                    HStack(alignment: .center, spacing: 14) {
                        Text(s.rawValue.capitalized).font(Font.geist(12, .medium)).foregroundStyle(Ink.onVariant).frame(width: 64, alignment: .leading)
                        ForEach(Array(looks.prefix(4).enumerated()), id: \.offset) { _, l in AgentLiveAvatar(look: l, state: s, size: 96) }
                        ForEach(Array(looks.enumerated()), id: \.offset) { _, l in AgentLiveAvatar(look: l, state: s, size: 28) }
                        enlarged(looks[0], s); enlarged(looks[4], s)
                    }
                }
                // Two moving frames: the idle blink (lids shut) and the working breath at its peak.
                HStack(alignment: .center, spacing: 14) {
                    Text("Blink").font(Font.geist(12, .medium)).foregroundStyle(Ink.onVariant).frame(width: 64, alignment: .leading)
                    ForEach(Array(looks.prefix(4).enumerated()), id: \.offset) { _, l in AgentAvatar(look: l, size: 96, pose: AgentAvatarPose(lid: 1)) }
                    ForEach(Array(looks.enumerated()), id: \.offset) { _, l in
                        AgentAvatar(look: l, size: 28, pose: AgentAvatarPose(dx: -0.07)).scaleEffect(x: 0.985, y: 1.03, anchor: .bottom)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Ink.surface)
        }
        snap(view, size: NSSize(width: 1080, height: 640), dark: dark, to: out)
    }

    /// Round 16, slice 1: the dock's moon labels (always on the dock's dark base).
    private static func drawEdgeLabels(_ rows: [(AgentJobView, AgentBot?)], dark: Bool, to out: URL) {
        let view = ThemedRoot {
            VStack(alignment: .trailing, spacing: 10) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in EdgeAgentLabel(job: r.0, bot: r.1, palette: .standard) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: DockPalette.standard.base))
        }
        snap(view, size: NSSize(width: 300, height: 170), dark: dark, to: out)
    }

    private static func snap<V: View>(_ view: V, size: NSSize, dark: Bool, to out: URL) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
        }
        print("AGENTSSHOT \(out.path)")
    }

    static func renderShot(to url: URL) -> Never {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("merlin-agents-shot-\(UUID().uuidString)")
        let d = UserDefaults(suiteName: "merlin.agents.shot")!
        d.removePersistentDomain(forName: "merlin.agents.shot")
        let pool = AgentPool(makeTools: { _ in nil }, saveNote: { _, _ in "" }, report: { _ in }, spend: AgentSpend(defaults: d), store: d)
        let store = AgentBots(pool: pool, folder: dir)
        Motion.still = true // every effect at its final frame: the picture never waits for a clock
        let tutor = store.create(name: "Physics tutor", role: "explains physics step by step", model: "sonnet")
        let helper = store.create(name: "Email helper", role: "drafts my emails", model: "haiku")
        if let tutor { store.setEffort("high", bot: tutor.id) }
        let essay = store.create(name: "Essay coach", role: "reads my essay drafts", model: "opus")
        // Round 16, slice 1: three more agents (idle, so the list shows their pictures), and a look for each agent, set
        // as the sheet saves it, so every picture shows a different one.
        let music = store.create(name: "Music finder", role: "finds songs for my mood", model: "haiku")
        let coder = store.create(name: "Code buddy", role: "helps with my Python homework", model: "sonnet")
        let trip = store.create(name: "Trip planner", role: "plans weekend trips", model: "sonnet")
        let looks: [(AgentBot?, AgentAvatarLook)] = [
            // Merlin (the default agent) keeps no saved look: it shows its fixed default (`AgentAvatarLook.merlin`).
            (tutor, AgentAvatarLook(shape: .square, colour: .blue, eyes: .dots, accessory: .glasses)),
            (helper, AgentAvatarLook(shape: .peak, colour: .violet, eyes: .happy, accessory: .none)),
            (essay, AgentAvatarLook(shape: .cat, colour: .coral, eyes: .sleepy, accessory: .crown)),
            (music, AgentAvatarLook(shape: .bear, colour: .pink, eyes: .wink, accessory: .headphones)),
            (coder, AgentAvatarLook(shape: .hex, colour: .teal, eyes: .wide, accessory: .antenna)),
            (trip, AgentAvatarLook(shape: .pill, colour: .amber, eyes: .dots, accessory: .bow)),
        ]
        for (b, l) in looks { if let b { store.setLook(l, bot: b.id) } }
        if let m = store.defaultBot {
            store.debugAppend(.user, "what do I have this week for physics?", to: m.id)
            store.debugAppend(.agent, "Your teacher wants **chapter 4** read by Monday, and the physics test is on **Thursday at 10:00**. I put both in your Physics note.",
                              cost: 0.04,
                              cards: [AgentCard(kind: "email", title: "Homework for Monday", subtitle: "Ms Patel · Monday 1 December",
                                                detail: "Please read chapter 4 (forces) and do questions 1 to 6 before the lesson."),
                                      AgentCard(kind: "event", title: "Physics test", subtitle: "Thursday 4 December, 10:00", detail: "Room 12"),
                                      AgentCard(kind: "agent", title: "Asked Physics tutor", subtitle: "Chapter 4 is about forces and Newton's laws.", detail: "", agentID: tutor?.id)],
                              steps: ["Reading your inbox", "Reading your calendar", "Writing in Physics"], to: m.id)
            store.debugAppend(.user, "find two sources on price ceilings and put them in my economics note", to: m.id)
            var work = AgentPool.fixtures[0]
            work.botID = m.id
            work.steps = ["Searching “price ceilings examples”", "Checked by your rules", "Reading: econlib.org", "Blocked by your rule: Don't read my mail", "Reading: britannica.com"]
            work.step = "Reading: britannica.com"
            work.cards = [AgentCard(kind: "link", title: "econlib.org", subtitle: "Web page", detail: "https://www.econlib.org/library/Enc/PriceControls.html",
                                    url: "https://www.econlib.org/library/Enc/PriceControls.html")]
            var wait = AgentPool.fixtures[1]
            wait.botID = essay?.id
            pool.debugShow([work, wait])
            // Round 13: one routine in the Routines list, and one held question of a routine's run.
            var r = AgentSchedule(botID: m.id, task: "Check my inbox for homework and put each new task in my Physics note",
                                  when: .weekdays(hour: 17, minute: 30), created: Date())
            r.lastResult = "Wrote 2 tasks in Physics"
            store.schedules.debugAdd(r)
            store.debugAppend(.user, "Check my inbox for homework and put each new task in my Physics note", routine: "Routine: weekdays at 17:30", to: m.id)
            var held = AgentQuestion(title: "Send this email to ms.patel@school.org?",
                                     detail: "Subject: Chapter 4 questions\n\nHello Ms Patel, I have done questions 1 to 6. Thank you.",
                                     yes: "Send", no: "Don't send")
            held.rule = AgentRules.ruleLine("Ask before any email to a teacher")
            store.debugHold(held, seconds: 222, to: m.id)
            if let tutor { store.markUnread(tutor.id); store.markUnread(tutor.id) }
            // Round 13, slice 2: a question another agent asked (not Merlin's words), and its answer.
            if let helper {
                store.debugAppend(.user, "What is chapter 4 of the physics book about, in one line?", fromAgent: "Merlin", to: helper.id)
                store.debugAppend(.agent, "Chapter 4 is about forces and Newton's laws. I asked the tutor to be sure.", cost: 0.01,
                                  cards: [AgentCard(kind: "agent", title: "Asked Physics tutor", subtitle: "Chapter 4: forces and Newton's three laws.", detail: "", agentID: tutor?.id)],
                                  to: helper.id)
                // Round 16, slice 4: an answer with no web use ("Pages used: none" is not shown) and one with a real list (kept).
                store.debugAppend(.user, "how many days are there in a leap year?", to: helper.id)
                store.debugAppend(.agent, "A leap year has **366 days**: the extra day is 29 February.\n\nPages used: none", cost: 0.01, to: helper.id)
                store.debugAppend(.user, "what does the school say about late homework?", to: helper.id)
                store.debugAppend(.agent, "Late homework loses one grade a day.\n\nPages used:\nhttps://school.example/homework-rules", cost: 0.02, to: helper.id)
            }
        }
        // Round 13, slice 3: two taught tasks (chips in the empty chat, the Taught list in the teach picture).
        if let tutor {
            _ = store.teach(name: "Weekly report", steps: "Open my Physics note\nList what is due this week\nPut the list at the top", bot: tutor.id)
            _ = store.teach(name: "Revision plan", steps: "Read my calendar for the week\nPlan 30 minutes of physics each free evening", bot: tutor.id)
            _ = store.setRules("Never message anyone but my teacher\nAsk before any spend\nDon't read my mail", bot: tutor.id)
        }
        // Round 13, slice 5: three suggestion cards (open, applied, out of date) in the essay coach's chat.
        if let essay {
            func card(_ target: String, _ old: String, _ new: String, _ reason: String, web: Bool = false, _ status: AgentSuggestion.Status) {
                let sg = AgentSuggestion(target: target, taughtID: nil, reason: reason, baseText: old, baseHash: AgentSuggest.sha(old), newText: new,
                                         readWeb: web, readPrivate: false, status: status, decided: status == .open ? nil : Date())
                store.appendSuggestion(AgentMessage(id: UUID(), role: .agent, text: sg.title, date: Date(), suggestion: sg), to: essay.id)
            }
            store.debugAppend(.user, "check the structure of my essay draft", to: essay.id)
            store.debugAppend(.agent, "The argument is clear. Paragraph 3 needs a source for its main claim.", cost: 0.02, to: essay.id)
            card("role", "reads my essay drafts", "reads my essay drafts and checks each claim has a source",
                 "Most of your questions are about sources.", .applied)
            card("role", "reads my essay drafts", "reads my essay drafts aloud", "Shorter answers.", .outOfDate)
            card("taught:Draft check", "Read the draft\nList weak paragraphs\nWrite the list in my Essay note",
                 // Repair 3, finding 5: a long new text, so the picture shows the card grow (no clip, no scroll).
                 "Read the draft\nList weak paragraphs, with the reason for each\nCheck each claim has a source\nMark each claim with no source\n"
                 + "Check the introduction states the argument\nCheck each paragraph starts with its point\nCheck the conclusion answers the question\n"
                 + "Count the words against the limit\nList spelling mistakes\nList the three most important fixes first\nWrite the list in my Essay note\n"
                 + "Say how long the fixes should take",
                 "Each time I list a weak paragraph you ask why, and claims without a source were the main problem today.", web: true, .open)
            // Slice A: a suggested NEW taught task (every step shown, all added lines), under an answer with "Save as a task".
            store.debugAppend(.user, "find two sources for paragraph 3 and add them to my Essay note", to: essay.id)
            store.debugAppend(.agent, "I added two sources for paragraph 3 to your **Essay** note.", cost: 0.03,
                              steps: ["Searching: minimum wage employment evidence", "Checked by your rules", "Reading: econlib.org",
                                      "Reading: britannica.com", "Writing in Essay"], to: essay.id)
            card("new:Find essay sources", "", "Search the web for evidence on the paragraph's claim\nRead the two best sources\n"
                 + "Write each source with its link in my Essay note", "You asked for sources three times this week.", web: true, .open)
        }
        // Round 13, slice 6: a group chat (mention chips, answers with marks, the hint, a refusal, one member thinking)
        // and an empty group.
        var groupID: UUID?, emptyGroupID: UUID?
        if let tutor, let helper, let essay {
            let g = store.groups.create(name: "Study team", members: [tutor.id, helper.id, essay.id])
            emptyGroupID = store.groups.create(name: "Revision", members: [tutor.id, essay.id])?.id
            if let g {
                groupID = g.id
                func add(_ role: AgentGroupMessage.Role, _ text: String, _ bot: AgentBot? = nil, cost: Double? = nil, mentions: [UUID]? = nil) {
                    store.groups.debugAppend(AgentGroupMessage(id: UUID(), role: role, text: text, date: Date(), botID: bot?.id, botName: bot?.name,
                                                               state: role == .agent ? .done : nil, costUSD: cost, mentions: mentions), to: g.id)
                }
                add(.user, "@Physics tutor and @Essay coach: what should I revise first for Thursday?", mentions: [tutor.id, essay.id])
                add(.agent, "Start with **Newton's second law**: it is half of chapter 4. Then do questions 1 to 6.", tutor, cost: 0.03)
                add(.agent, "Your essay can wait until Friday. Ask @Email helper to tell Ms Patel if you need more time.", essay, cost: 0.02)
                add(.user, "thanks both")
                add(.app, AgentGroupRouting.hint)
                add(.user, "@Email helper draft a note to Ms Patel asking for one more day", mentions: [helper.id])
                let tj = AgentJobView(id: UUID(), name: helper.name, task: "draft a note", state: .working, step: "Writing a draft",
                                      started: Date().addingTimeInterval(-12), ended: nil, tokens: 0, costUSD: nil, resultNote: nil, result: nil,
                                      botID: helper.id, origin: .user)
                pool.debugShow(pool.jobs + [tj])
                store.groups.debugRunning(g.id, bot: helper.id, job: tj.id)
            }
        }
        func draw(_ select: UUID?, dark: Bool, routines: Bool = false, group: UUID? = nil, to out: URL) {
            let view = ThemedRoot { AgentsView(store: store, pool: pool, selected: select, showRoutines: routines, group: group) }.frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(origin: .zero, size: size)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = host.appearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
            }
            print("AGENTSSHOT \(out.path)")
        }
        let base = url.deletingPathExtension().path
        draw(nil, dark: false, routines: true, to: url)
        draw(tutor?.id, dark: false, to: URL(fileURLWithPath: base + "-empty.png"))
        draw(nil, dark: true, to: URL(fileURLWithPath: base + "-dark.png"))
        draw(helper?.id, dark: false, to: URL(fileURLWithPath: base + "-ask.png"))
        draw(essay?.id, dark: false, to: URL(fileURLWithPath: base + "-suggest.png"))
        draw(essay?.id, dark: true, to: URL(fileURLWithPath: base + "-suggest-dark.png"))
        draw(nil, dark: false, group: groupID, to: URL(fileURLWithPath: base + "-group.png"))
        draw(nil, dark: true, group: groupID, to: URL(fileURLWithPath: base + "-group-dark.png"))
        draw(nil, dark: false, group: emptyGroupID, to: URL(fileURLWithPath: base + "-group-empty.png"))
        if let tutor {
            drawTeach(store: store, bot: tutor, to: URL(fileURLWithPath: base + "-teach.png"))
            drawTeach(store: store, bot: tutor, dark: true, to: URL(fileURLWithPath: base + "-teach-dark.png"))
            drawTeach(store: store, bot: tutor, rules: true, to: URL(fileURLWithPath: base + "-rules.png"))
            drawTeach(store: store, bot: tutor, dark: true, rules: true, to: URL(fileURLWithPath: base + "-rules-dark.png"))
            // Slice A: a long draft (12 steps, some of them long) so the picture shows the editor grow; one private.
            let long = (1...12).map { i in i % 3 == 0
                ? "Step \(i): read the newest page of the source and write its main claim, its date and its author in my Essay note under Sources"
                : "Step \(i): search the web for evidence on the claim" }
            drawTeach(store: store, bot: tutor, draft: AgentSelfTaught.Draft(name: "Find essay sources", steps: long, privateData: false),
                      to: URL(fileURLWithPath: base + "-teach-draft.png"))
            drawTeach(store: store, bot: tutor, dark: true, draft: AgentSelfTaught.Draft(name: "Find essay sources", steps: Array(long.prefix(5)), privateData: true),
                      to: URL(fileURLWithPath: base + "-teach-draft-dark.png"))
            // The New and Edit sheets with the Model list closed and open, light and dark.
            for dark in [false, true] {
                let t = dark ? "-dark" : ""
                drawSheet(store: store, bot: nil, dark: dark, open: nil, to: URL(fileURLWithPath: base + "-sheet-new\(t).png"))
                drawSheet(store: store, bot: nil, dark: dark, open: .model, to: URL(fileURLWithPath: base + "-sheet-new-model\(t).png"))
                drawSheet(store: store, bot: tutor, dark: dark, open: nil, to: URL(fileURLWithPath: base + "-sheet-edit\(t).png"))
                drawSheet(store: store, bot: tutor, dark: dark, open: .model, to: URL(fileURLWithPath: base + "-sheet-edit-model\(t).png"))
            }
            drawSheet(store: store, bot: nil, dark: false, open: .effort, to: URL(fileURLWithPath: base + "-sheet-new-effort.png"))
            // Round 16, slice 4: the Edit sheet with the Effort list open over the Rules box.
            drawSheet(store: store, bot: tutor, dark: false, open: .effort, to: URL(fileURLWithPath: base + "-sheet-edit-effort.png"))
            drawSheet(store: store, bot: tutor, dark: true, open: .effort, to: URL(fileURLWithPath: base + "-sheet-edit-effort-dark.png"))
            // Round 16, slice 4: a note with a table, drawn off screen.
            for dark in [false, true] { MainActor.assumeIsolated { drawNote(dark: dark, to: URL(fileURLWithPath: base + "-note-table\(dark ? "-dark" : "").png")) } }
            MainActor.assumeIsolated { drawNote(dark: false, wide: true, to: URL(fileURLWithPath: base + "-note-table-wide.png")) }
            // Repair 4a: a small table that fits (light, dark), the wide sample at the default width, and in a wider note.
            for dark in [false, true] { MainActor.assumeIsolated { drawNote(dark: dark, text: smallTableSample, height: 190, to: URL(fileURLWithPath: base + "-note-small\(dark ? "-dark" : "").png")) } }
            MainActor.assumeIsolated { drawNote(dark: false, wide: true, to: URL(fileURLWithPath: base + "-note-wide-default.png")) }
            MainActor.assumeIsolated { drawNote(dark: false, wide: true, width: 1300, height: 230, to: URL(fileURLWithPath: base + "-note-wide-wider.png")) }
            // Round 16, slice 3: the Edit sheet of an agent with its own picture (a generated test pattern, saved in
            // this temporary folder): both picture buttons show; a still always draws the character instead.
            if let pattern = AgentPhotoImage.testPattern(width: 320, height: 200) {
                store.setPhoto(pattern, bot: tutor.id)
                for dark in [false, true] {
                    drawSheet(store: store, bot: tutor, dark: dark, open: nil, to: URL(fileURLWithPath: base + "-sheet-edit-photo\(dark ? "-dark" : "").png"))
                    // Repair 3a: a Save whose picture did not save keeps the sheet open with the picture's line.
                    drawSheet(store: store, bot: tutor, dark: dark, open: nil, photoProblem: .notSaved,
                              to: URL(fileURLWithPath: base + "-sheet-edit-photo-notsaved\(dark ? "-dark" : "").png"))
                }
                store.removePhoto(bot: tutor.id)
            }
        }
        // Round 16, slice 1: every part of the picture at list size, enlarged and large; and a moon's label in the dock.
        for dark in [false, true] {
            let t = dark ? "-dark" : ""
            MainActor.assumeIsolated { drawAvatars(dark: dark, to: URL(fileURLWithPath: base + "-avatars\(t).png")) }
            MainActor.assumeIsolated { drawAvatarStates(dark: dark, to: URL(fileURLWithPath: base + "-states\(t).png")) }
            if let tutor, let music {
                var a = AgentPool.fixtures[0]; a.botID = tutor.id; a.name = "Chapter 4 summary"; a.step = "Reading: Physics"
                var b = AgentPool.fixtures[0]; b.botID = music.id; b.name = "Study playlist"; b.step = "Searching: calm piano"
                drawEdgeLabels([(a, store.bots.first { $0.id == tutor.id }), (b, store.bots.first { $0.id == music.id }), (AgentPool.fixtures[1], nil)],
                               dark: dark, to: URL(fileURLWithPath: base + "-edge\(t).png"))
            }
        }
        // The list with every agent idle, so all seven pictures show (drawn last: it clears the jobs).
        pool.debugShow([])
        draw(music?.id, dark: false, to: URL(fileURLWithPath: base + "-roster.png"))
        draw(music?.id, dark: true, to: URL(fileURLWithPath: base + "-roster-dark.png"))
        try? FileManager.default.removeItem(at: dir)
        d.removePersistentDomain(forName: "merlin.agents.shot")
        exit(0)
    }
}

// MARK: Rules (round 13, slice 4)

/// The edit sheet's "Rules" part: Merlin types plain-English rules, one a line (at most 10 lines, 1,000 characters).
/// Only this field writes them; Merlin checks each risky step of the agent against them before it runs.
private struct AgentRulesField: View {
    @Binding var text: String

    var body: some View {
        let lines = AgentRules.lines(text)
        let chars = lines.joined(separator: "\n").count
        let over = AgentRules.problem(text) != nil
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("Rules").font(Font.geist(12, .semibold)).foregroundStyle(Ink.onSurface)
                Spacer()
                Text("\(lines.count)/\(AgentRules.maxLines) · \(chars)/\(AgentRules.maxChars)")
                    .font(Font.geist(11).monospacedDigit())
                    .foregroundStyle(over ? Ink.error : Ink.onVariant)
                    .contentTransition(.numericText())
                    .animation(Motion.reduceMotion ? nil : .easeOut(duration: 0.15), value: chars)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text).accessibilityLabel("Rules")
                    .font(Font.geist(12.5))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                if text.isEmpty {
                    Text("One rule on each line, for example:\nNever message anyone but Mum\nAsk before any spend")
                        .font(Font.geist(12.5)).foregroundStyle(Ink.onVariant.opacity(0.7))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 78)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(over ? Ink.error.opacity(0.6) : Ink.outline.opacity(0.18), lineWidth: 1))
            .animation(AgentMotion.hover, value: over)
        }
    }
}

/// "Your rule: …" on a held card in the chat (the dialog panel shows the same line).
struct AgentRuleTag: View {
    let text: String

    var body: some View {
        Label { Text(text).font(Font.geist(11.5, .medium)) } icon: {
            Image(systemName: "checklist").font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(Ink.onSurface)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Ink.high, in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
        .merlinArrival()
    }
}

/// The mark of a finished step line: a rule check gets its own small symbol, every other step the drawn tick.
struct AgentStepGlyph: View {
    let line: String
    let color: Color
    var size: CGFloat = 11

    var body: some View {
        if line.hasPrefix("Blocked by your rule") {
            Image(systemName: "hand.raised.fill").font(.system(size: size - 1, weight: .semibold)).foregroundStyle(Color.orange)
        } else if line == "Checked by your rules" {
            Image(systemName: "checkmark.shield").font(.system(size: size - 1, weight: .semibold)).foregroundStyle(color)
        } else {
            DrawnTick(color: color, size: size)
        }
    }
}

/// Round 16, slice 4: the text of an agent's answer as shown. The prompt asks a run for a closing "Pages used:" list; with
/// no web use it comes back as "Pages used: none" or an empty "Pages used:". That line is not shown. A real list is kept.
/// Display only: the stored text is not changed.
enum AgentAnswerText {
    static func shown(_ text: String) -> String {
        guard text.range(of: "pages used", options: .caseInsensitive) != nil else { return text }
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let k = lines.lastIndex(where: { isMarker($0) }) else { return text }
        // What follows the words on the line itself, and the lines under it, must all be empty or "none".
        let inline = lines[k].replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " \t#_"))
        let rest = String(inline.dropFirst("pages used".count))
        let tail = ([rest] + lines[(k + 1)...]).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t:.-–—*_`"))
        }.filter { !$0.isEmpty }
        guard tail.allSatisfy({ ["none", "n/a", "no pages", "no web pages", "nothing"].contains($0.lowercased()) }) else { return text }
        var kept = Array(lines[..<k])
        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
        return kept.joined(separator: "\n")
    }

    /// A line that starts with "Pages used" (bold, a heading mark or a colon allowed).
    private static func isMarker(_ line: String) -> Bool {
        let t = line.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " \t#_"))
        return t.lowercased().hasPrefix("pages used")
    }
}
