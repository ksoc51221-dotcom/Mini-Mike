import SwiftUI

// Round 19 build 5, C7: the Task memory part of Settings > Privacy. The owner sees every fact and task, deletes one
// line, puts back a replaced fact, or deletes all. Deleting is by this view only (nothing spoken deletes); there is no bin.

/// The section's words, in one place so the caps in the text stay in step with the store (a source row checks it).
@MainActor
enum TaskMemoryCopy {
    /// Decision 12, exact.
    static let about = "Merlin keeps the words of your requests on this Mac. It keeps a result only for an action Merlin did "
        + "itself, such as a timer, a reminder or a note. It does not keep results from the web, from a chat or from your private data."
    static let limits = "Passwords and codes are never kept. Merlin keeps at most \(TaskMemory.maxEntries) tasks and "
        + "\(TaskMemory.maxFacts) facts; when a list is full, the oldest goes. Only this list deletes them."
    static let locked = "A task memory file could not be read, so Merlin does not change it. Nothing new is kept until it reads again."
    static let noResult = "no result kept"
    static let recentCount = 50
    static func deleteAllQuestion(tasks: Int, facts: Int) -> String {
        "Delete all \(tasks) past tasks and \(facts) facts? This cannot be undone."
    }
}

/// Shows the app's store (`TaskMemory.live`); before the launch sets it, one plain line.
struct TaskMemoryPanel: View {
    var body: some View {
        if let memory = TaskMemory.live {
            TaskMemorySection(memory: memory)
        } else {
            Text("Task memory is not loaded.").font(.geist(12)).foregroundStyle(Theme.inkSecondary.color)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TaskMemorySection: View {
    @ObservedObject var memory: TaskMemory
    @State private var confirmingDeleteAll = false

    private static let day = Date.FormatStyle().day().month(.abbreviated)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(TaskMemoryCopy.about).font(.geist(12)).foregroundStyle(Theme.inkSecondary.color)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            Text(TaskMemoryCopy.limits).font(.geist(12)).foregroundStyle(Theme.inkSecondary.color)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if memory.locked || memory.factsLocked {
                Text(TaskMemoryCopy.locked).font(.geist(12)).foregroundStyle(Theme.alert.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            heading("What Merlin knows")
            if memory.facts.isEmpty {
                plain("Nothing yet.")
            } else {
                ForEach(memory.facts) { fact in factRow(fact) }
            }
            heading("Recent tasks")
            if memory.entries.isEmpty {
                plain("No tasks yet.")
            } else {
                ForEach(memory.entries.prefix(TaskMemoryCopy.recentCount)) { entry in taskRow(entry) }
            }
            if !memory.entries.isEmpty || !memory.facts.isEmpty {
                Button("Delete all…", role: .destructive) { confirmingDeleteAll = true }
                    .font(.geist(12, .medium)).foregroundStyle(Theme.alert.color).buttonStyle(.plain)
                    .confirmationDialog(TaskMemoryCopy.deleteAllQuestion(tasks: memory.entries.count, facts: memory.facts.count),
                                        isPresented: $confirmingDeleteAll) {
                        Button("Delete all", role: .destructive) {
                            memory.deleteAll()
                            memory.deleteAllFacts()
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.geist(12, .medium)).foregroundStyle(Theme.ink.color).padding(.top, 4)
    }

    private func plain(_ text: String) -> some View {
        Text(text).font(.geist(12)).foregroundStyle(Theme.inkSecondary.color)
    }

    private func factRow(_ fact: TaskFact) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(fact.key) = \(fact.value)").font(.geist(12)).foregroundStyle(Theme.ink.color)
                    + Text("  (you said, \(fact.date.formatted(Self.day)))").font(.geist(11)).foregroundStyle(Theme.inkSecondary.color)
                if let was = fact.was {
                    HStack(spacing: 8) {
                        Text("was: \(was)").font(.geist(11)).foregroundStyle(Theme.inkSecondary.color)
                        Button("Undo") { memory.undoReplace(fact.id) }
                            .font(.geist(11, .medium)).foregroundStyle(Theme.ink.color).buttonStyle(.plain)
                    }
                }
            }
            Spacer(minLength: 8)
            deleteButton("Delete this fact") { memory.deleteFact(fact.id) }
        }
    }

    private func taskRow(_ entry: TaskEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.words).font(.geist(12)).foregroundStyle(Theme.ink.color).lineLimit(2)
                Text(([entry.date.formatted(Self.day), entry.ok ? "done" : "not done", entry.result ?? TaskMemoryCopy.noResult] + entry.apps)
                        .joined(separator: " · "))
                    .font(.geist(11)).foregroundStyle(Theme.inkSecondary.color).lineLimit(1)
            }
            Spacer(minLength: 8)
            deleteButton("Delete this task") { memory.delete(entry.id) }
        }
    }

    private func deleteButton(_ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.inkSecondary.color)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}
