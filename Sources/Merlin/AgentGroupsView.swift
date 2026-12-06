import AppKit
import SwiftUI

// Round 13, slice 6: the group chat in the Agents window (sidebar section, sheet, chat, @-completion).

/// The New group / Edit sheet's subject.
struct AgentGroupDraft: Identifiable {
    let id = UUID()
    /// The group being edited; nil: a new group.
    let editing: UUID?
}

/// The first two members' marks, overlapping on a diagonal (the group's mark in the sidebar and the chat header).
/// Round 16: two pictures read at this size; a third made a cluttered pile. Repair 1: the front mark is cut out of the
/// back one by a thin ring (it shows whatever is behind: the window, a hovered or a selected row), and a small "+n"
/// badge, cut out the same way, counts the members not shown.
struct AgentGroupMarks: View {
    let bots: [AgentBot]
    var size: CGFloat = 28
    var jobs: [UUID: AgentJobView] = [:]
    /// Each member's last ended job (`pool.history`): a job that just ended well plays the done hop.
    var ended: [UUID: AgentJobView] = [:]

    /// The members' jobs that run for this group now (`running`: member id → job id), as the group chat shows them.
    static func jobs(_ bots: [AgentBot], running: [UUID: UUID], pool: [AgentJobView]) -> [UUID: AgentJobView] {
        var out: [UUID: AgentJobView] = [:]
        for b in bots { if let jid = running[b.id], let j = pool.first(where: { $0.id == jid }) { out[b.id] = j } }
        return out
    }
    /// Each member's last ended job (newest first in `history`), as the roster row finds it.
    static func ended(_ bots: [AgentBot], history: [AgentJobView]) -> [UUID: AgentJobView] {
        var out: [UUID: AgentJobView] = [:]
        for b in bots { if let j = history.first(where: { $0.botID == b.id }) { out[b.id] = j } }
        return out
    }

    /// The badge for the members after the first two ("+1", "+4"); nil for two or fewer.
    static func extra(_ count: Int) -> String? { count > 2 ? "+\(count - 2)" : nil }
    /// The cut-out ring's width.
    static func ring(_ size: CGFloat) -> CGFloat { max(1.5, size * 0.06) }

    /// The badge's capsule in the icon's square (top right), sized for its text.
    static func badgeRect(_ text: String, size: CGFloat) -> CGRect {
        let font = badgeFont(size)
        let w = font * (0.6 * CGFloat(text.count) + 0.7), h = font * 1.35
        return CGRect(x: size - w + ring(size) * 0.5, y: -ring(size) * 0.5, width: w, height: h)
    }
    static func badgeFont(_ size: CGFloat) -> CGFloat { max(8, size * 0.27) }

    /// Each mark with the cut-outs above it taken away (plain path maths, no blend modes: it draws the same on screen,
    /// off screen and in any row colour).
    private struct Cut: Shape {
        var holes: [Path]
        func path(in rect: CGRect) -> Path {
            guard var hole = holes.first else { return Path(rect) }
            for h in holes.dropFirst() { hole = hole.union(h) }
            return Path(rect.insetBy(dx: -rect.width, dy: -rect.height)).subtracting(hole)
        }
    }

    var body: some View {
        let shown = Array(bots.prefix(2))
        let small = size * 0.7
        let step = size - small
        let ring = Self.ring(size)
        let extra = Self.extra(bots.count)
        let badge = extra.map { Self.badgeRect($0, size: size) }
        // The holes, in the icon's square: a disc a little larger than the front body; the badge and its ring.
        let front: Path? = shown.count > 1 ? {
            let box = AgentAvatarDrawing.box(shown[1].avatar, side: small)
            let d = box.width + 2 * ring
            return Path(ellipseIn: CGRect(x: step + box.midX - d / 2, y: step + box.midY - d / 2, width: d, height: d))
        }() : nil
        let badgeHole: Path? = badge.map { r in
            let o = r.insetBy(dx: -ring, dy: -ring)
            return Path(roundedRect: o, cornerRadius: o.height / 2)
        }
        ZStack(alignment: .topLeading) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, b in
                let off = CGFloat(i) * step
                // A hole is given in the icon's square; the mark's own square starts at (off, off).
                let holes = (i == 0 ? [front, badgeHole] : [badgeHole]).compactMap { $0 }
                    .map { $0.offsetBy(dx: -off, dy: -off) }
                AgentMark(bot: b, job: jobs[b.id], size: small, ended: ended[b.id], live: true)
                    .mask(Cut(holes: holes))
                    .offset(x: off, y: off)
            }
            if let extra, let badge {
                Text(extra)
                    .font(Font.geist(Self.badgeFont(size), .semibold)).monospacedDigit().tracking(-0.2)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(Ink.onSurface)
                    .frame(width: badge.width, height: badge.height)
                    .background(Ink.container, in: Capsule())
                    .offset(x: badge.minX, y: badge.minY)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// New group / Edit: a name and 2 to 6 agents (Merlin's clicks; no tool reaches this).
struct AgentGroupSheet: View {
    @ObservedObject var store: AgentBots
    let draft: AgentGroupDraft
    let done: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked: [UUID] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.editing == nil ? "New group" : "Edit group").font(Font.geist(16, .semibold))
            TextField("Name (for example: Study team)", text: $name).textFieldStyle(.roundedBorder)
            Text("Pick \(AgentGroupStore.minMembers) to \(AgentGroupStore.maxMembers) agents. In the group, only the agents you @mention answer.")
                .font(Font.geist(11)).foregroundStyle(Ink.onVariant)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.bots) { b in
                        let on = picked.contains(b.id)
                        Button {
                            if on { picked.removeAll { $0 == b.id } } else if picked.count < AgentGroupStore.maxMembers { picked.append(b.id) }
                        } label: {
                            HStack(spacing: 9) {
                                AgentMark(bot: b, job: nil, size: 22)
                                Text(b.name).font(Font.geist(13)).foregroundStyle(Ink.onSurface).lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 14))
                                    .foregroundStyle(on ? Ink.accent : Ink.onVariant)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(on ? Ink.high : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AgentPressStyle())
                        .animation(AgentMotion.hover, value: on)
                        .accessibilityLabel(b.name + (on ? ", in the group" : ""))
                    }
                }
            }
            .frame(maxHeight: 240)
            if let problem { Text(problem).font(Font.geist(12)).foregroundStyle(Ink.error) }
            HStack {
                Text("\(picked.count) of \(AgentGroupStore.maxMembers)").font(Font.geist(11).monospacedDigit()).foregroundStyle(Ink.onVariant)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.editing == nil ? "Create" : "Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            if let id = draft.editing, let g = store.groups.group(id) {
                name = g.name
                picked = g.members.filter { m in store.bots.contains { $0.id == m } }
            }
        }
    }

    private func save() {
        let g = store.groups
        if let why = g.problem(name: name, members: picked, editing: draft.editing) { problem = why; return }
        if let id = draft.editing {
            guard g.update(id, name: name, members: picked) else { problem = "Not saved."; return }
            done(id)
        } else {
            guard let new = g.create(name: name, members: picked) else { problem = "Not saved."; return }
            done(new.id)
        }
        dismiss()
    }
}

/// The group chat: Merlin's messages (mention chips), each answer with its agent's mark, the app's lines, and a
/// small thinking orb for each member that runs for this group now.
struct AgentGroupChatView: View {
    @ObservedObject var store: AgentBots
    @ObservedObject var pool: AgentPool
    @ObservedObject var groups: AgentGroupStore
    let groupID: UUID
    /// The header's Edit button: opens the same group sheet as the right-click "Edit…".
    var onEdit: () -> Void = {}
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var ledger = AgentMotion.Ledger()
    @State private var sendBursts = 0
    /// The highlighted row of the @ popup (arrow keys move it; Tab or Return takes it).
    @State private var pick = 0

    private var group: AgentGroup? { groups.group(groupID) }
    private var members: [AgentBot] { (group?.members ?? []).compactMap { m in store.bots.first { $0.id == m } } }
    private var runningJobs: [(bot: AgentBot, job: AgentJobView)] {
        let map = groups.running[groupID] ?? [:]
        return members.compactMap { b in map[b.id].flatMap { jid in pool.jobs.first { $0.id == jid } }.map { (b, $0) } }
    }

    var body: some View {
        let messages = group?.messages ?? []
        ledger.seed(messages.map(\.id))
        if !AgentsWindow.isOpen { messages.forEach { ledger.record($0.id) } }
        let live = runningJobs
        return VStack(spacing: 0) {
            header(live)
            ScrollViewReader { proxy in
                ScrollView {
                    // Repair 6: a VStack (a LazyVStack's prefetch could loop under a long answer; see AgentChatView).
                    VStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty && live.isEmpty { empty }
                        ForEach(messages) { m in
                            let play = AgentsWindow.isOpen && !ledger.played(m.id)
                            message(m, play: play)
                                .id(m.id)
                                .merlinArrival(play: play)
                                .onAppear { ledger.record(m.id) }
                        }
                        ForEach(live, id: \.job.id) { r in thinking(r.bot, r.job).merlinArrival() }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.never)
                .onChange(of: messages.count) { _, _ in
                    withAnimation(Motion.reduceMotion ? nil : AgentMotion.arrive) { proxy.scrollTo("end") }
                }
                .onChange(of: live.count) { _, _ in proxy.scrollTo("end") }
                .onAppear { proxy.scrollTo("end") }
            }
            .animation(AgentMotion.arriveOrFade, value: messages.count)
            .animation(AgentMotion.arriveOrFade, value: live.count)
            composer
        }
        .onAppear { focused = true }
    }

    private func header(_ live: [(bot: AgentBot, job: AgentJobView)]) -> some View {
        let jobs = Dictionary(live.map { ($0.bot.id, $0.job) }, uniquingKeysWith: { a, _ in a })
        return HStack(spacing: 10) {
            Button(action: onEdit) {
                HStack(spacing: 10) {
                    AgentGroupMarks(bots: members, size: 28, jobs: jobs, ended: AgentGroupMarks.ended(members, history: pool.history))
                    Text(group?.name ?? "").font(Font.geist(14, .semibold)).tracking(-0.1).foregroundStyle(Ink.onSurface).lineLimit(1)
                    Image(systemName: "pencil").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.onVariant.opacity(0.7))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(AgentPressStyle())
            .layoutPriority(1)
            .help(AgentsView.editLabel(group?.name ?? ""))
            .accessibilityLabel(AgentsView.editLabel(group?.name ?? ""))
            Text(members.map(\.name).joined(separator: " · ")).font(Font.geist(12)).foregroundStyle(Ink.onVariant).lineLimit(1)
            Spacer(minLength: 8)
            Text("\(members.count) agents").font(Font.geist(11, .medium)).foregroundStyle(Ink.onVariant)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Ink.container, in: Capsule())
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .padding(.top, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.outline.opacity(0.14)).frame(height: 1) }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            AgentGroupMarks(bots: members, size: 44, ended: AgentGroupMarks.ended(members, history: pool.history))
            Text("Ask with @").font(Font.geist(15, .semibold)).foregroundStyle(Ink.onSurface)
            Text("Only the agents you @mention answer. Each answers once for each message.")
                .font(Font.geist(12)).foregroundStyle(Ink.onVariant).multilineTextAlignment(.center)
            HStack(spacing: 6) {
                ForEach(members.prefix(3)) { b in
                    Button { insertMention(b) } label: {
                        Text("@" + b.name).font(Font.geist(12, .medium))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(AgentLook.of(b).color.opacity(0.14), in: Capsule())
                            .foregroundStyle(AgentLook.of(b).color)
                    }
                    .buttonStyle(AgentPressStyle())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
    }

    @ViewBuilder private func message(_ m: AgentGroupMessage, play: Bool) -> some View {
        switch m.role {
        case .user:
            HStack {
                Spacer(minLength: 120)
                Text(chips(m.text))
                    .font(Font.geist(14)).lineSpacing(2)
                    .foregroundStyle(Ink.onAccent).textSelection(.enabled)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(Ink.accent, in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16,
                                                                     bottomTrailingRadius: 4, topTrailingRadius: 16, style: .continuous))
            }
        case .app:
            HStack(spacing: 6) {
                Image(systemName: m.botID == nil ? "at" : "exclamationmark.circle").font(.system(size: 10, weight: .semibold))
                Text(m.text).font(Font.geist(11.5)).lineLimit(2)
            }
            .foregroundStyle(Ink.onVariant)
            .frame(maxWidth: .infinity)
        case .agent:
            let bot = store.bots.first { $0.id == m.botID }
            HStack(alignment: .top, spacing: 10) {
                Group {
                    if let bot { AgentMark(bot: bot, job: nil, size: 24) }
                    else {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.high).frame(width: 24, height: 24)
                            .overlay { Image(systemName: "person.fill").font(.system(size: 10)).foregroundStyle(Ink.onVariant) }
                    }
                }
                .padding(.top, 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.botName ?? bot?.name ?? "Agent").font(Font.geist(11, .medium))
                        .foregroundStyle(bot.map { AgentLook.of($0).color } ?? Ink.onVariant)
                    VStack(alignment: .leading, spacing: 5) {
                        WordReveal(text: AgentChatMarkdown.render(AgentAnswerText.shown(m.text)), play: play)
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
                    if let cards = m.cards, !cards.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .top), GridItem(.flexible(), alignment: .top)], alignment: .leading, spacing: 8) {
                            ForEach(Array(cards.enumerated()), id: \.element.id) { i, c in
                                AgentCardView(card: c, open: AgentChatView.cardAction(c, pool: pool), bot: AgentCardView.askedBot(c, in: store.bots)).merlinArrival(index: i, play: play)
                            }
                        }
                    }
                }
                .frame(maxWidth: 540, alignment: .leading)
                Spacer(minLength: 40)
            }
        }
    }

    /// Merlin's text with each real mention (a member, the same rule the routing uses) as a bold, tinted chip.
    private func chips(_ text: String) -> AttributedString {
        var a = AttributedString(text)
        for m in AgentGroupRouting.matches(in: text, members: members) {
            guard let lo = AttributedString.Index(m.range.lowerBound, within: a), let hi = AttributedString.Index(m.range.upperBound, within: a) else { continue }
            a[lo..<hi].font = Font.geist(14, .semibold)
            a[lo..<hi].backgroundColor = Color.white.opacity(0.2)
        }
        return a
    }

    private func footer(_ m: AgentGroupMessage) -> String? {
        var parts: [String] = []
        if let s = m.state, s != .done { parts.append(s.rawValue.capitalized) }
        if let c = m.costUSD { parts.append(String(format: "$%.2f", c)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// One compact row for a member that runs for this group: its orb, its name and step, Stop.
    private func thinking(_ bot: AgentBot, _ job: AgentJobView) -> some View {
        let waiting = job.state == .waiting
        return HStack(spacing: 8) {
            ThinkingOrb(state: AgentLook.orbState(job), size: 16, speed: waiting ? 0.4 : 1.0).frame(width: 18)
            Text(bot.name).font(Font.geist(12, .semibold)).foregroundStyle(AgentLook.of(bot).color).lineLimit(1)
            Text(waiting ? "Waiting for your yes in the dialog" : job.step).font(Font.geist(12))
                .foregroundStyle(waiting ? Color.orange : Ink.onVariant).lineLimit(1)
                .stepSweep(active: !waiting)
            Spacer(minLength: 8)
            Button { store.stop(bot.id) } label: {
                Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                    .frame(width: 22, height: 22)
                    .background(Ink.high, in: Circle())
            }
            .buttonStyle(AgentPressStyle())
            .foregroundStyle(Ink.onSurface)
            .help("Stop \(bot.name)")
            .accessibilityLabel("Stop \(bot.name)")
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Ink.container.opacity(0.7), in: Capsule())
        .frame(maxWidth: 420, alignment: .leading)
        .padding(.leading, 34)
    }

    // MARK: Composer and the @ popup

    /// The "@part" being typed at the end of the draft (nil: none): "@" at the start or after a space.
    static func typedMention(_ draft: String) -> String? {
        guard let at = draft.lastIndex(of: "@") else { return nil }
        if at > draft.startIndex, !draft[draft.index(before: at)].isWhitespace { return nil }
        let part = String(draft[draft.index(after: at)...])
        guard part.count <= 40, !part.contains("\n") else { return nil }
        return part
    }

    /// Members whose name starts with the typed part (members only).
    static func completions(_ draft: String, members: [AgentBot]) -> [AgentBot] {
        guard let part = typedMention(draft) else { return [] }
        let p = part.lowercased()
        let hits = members.filter { $0.name.lowercased().hasPrefix(p) }
        // A name already typed in full and closed needs no popup.
        if hits.count == 1, hits[0].name.lowercased() == p { return [] }
        return hits
    }

    private func complete(_ b: AgentBot) {
        guard let at = draft.lastIndex(of: "@") else { return }
        draft = String(draft[..<at]) + "@" + b.name + " "
        pick = 0
    }

    private func insertMention(_ b: AgentBot) {
        let sep = draft.isEmpty || draft.hasSuffix(" ") ? "" : " "
        draft += sep + "@" + b.name + " "
        focused = true
    }

    private var composer: some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hits = Self.completions(draft, members: members)
        return VStack(alignment: .leading, spacing: 6) {
            if !hits.isEmpty { popup(hits) }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message the group. Type @ to ask an agent.", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Font.geist(14))
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit {
                        if let b = hits[safe: pick] { complete(b) } else { send() }
                    }
                    .onKeyPress(.tab) {
                        guard let b = hits[safe: pick] else { return .ignored }
                        complete(b); return .handled
                    }
                    .onKeyPress(.downArrow) { guard !hits.isEmpty else { return .ignored }; pick = (pick + 1) % hits.count; return .handled }
                    .onKeyPress(.upArrow) { guard !hits.isEmpty else { return .ignored }; pick = (pick + hits.count - 1) % hits.count; return .handled }
                    .onChange(of: draft) { _, _ in pick = 0 }
                    .padding(.vertical, 3)
                Button {
                    if send() { sendBursts += 1 }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(!empty ? Ink.onAccent : Ink.onVariant)
                        .frame(width: 28, height: 28)
                        .background(!empty ? Ink.accent : Ink.high, in: Circle())
                }
                .buttonStyle(AgentPressStyle())
                .overlay { Burst(trigger: sendBursts, color: Ink.accent) }
                .disabled(empty)
                .help("Send (Return)")
                .accessibilityLabel("Send")
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
            .background(Ink.container, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .edgeLamp(cornerRadius: 18, focused: focused, lit: focused && !empty)
        }
        .animation(AgentMotion.arriveOrFade, value: hits.map(\.id))
        .padding(.horizontal, 18).padding(.bottom, 16).padding(.top, 6)
    }

    private func popup(_ hits: [AgentBot]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(hits.enumerated()), id: \.element.id) { i, b in
                Button { complete(b) } label: {
                    HStack(spacing: 8) {
                        AgentMark(bot: b, job: nil, size: 20)
                        Text(b.name).font(Font.geist(13, .medium)).foregroundStyle(Ink.onSurface)
                        if !b.role.isEmpty { Text(b.role).font(Font.geist(11)).foregroundStyle(Ink.onVariant).lineLimit(1) }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(i == pick ? Ink.high : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(AgentPressStyle())
            }
        }
        .padding(4)
        .frame(maxWidth: 320, alignment: .leading)
        .background(Ink.container, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Ink.outline.opacity(0.2), lineWidth: 1))
        .transition(Motion.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 4)).combined(with: .scale(scale: 0.98, anchor: .bottomLeading)))
        .accessibilityLabel("Agents to mention")
    }

    @discardableResult private func send() -> Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        draft = ""
        store.groupSend(text, group: groupID)
        return true
    }
}

/// The agent chat's markdown rule, shared with the group chat.
enum AgentChatMarkdown {
    static func render(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
