import Foundation

/// One folder's visible threads, or the unfiled threads after the folders.
public struct BotThreadGroup: Identifiable, Hashable, Sendable {
    public let project: BotProject?
    public let tasks: [BotTask]

    public var id: String { project.map { "project:\($0.id)" } ?? "unfiled" }
}

/// Pin, then newest update. Equal stamps keep the caller's order.
public func threadsInListOrder(_ threads: [BotTask]) -> [BotTask] {
    threads.sorted { lhs, rhs in
        let leftPinned = lhs.pinned == true
        let rightPinned = rhs.pinned == true
        if leftPinned != rightPinned { return leftPinned }
        return lhs.listStamp > rhs.listStamp
    }
}

extension BotTask {
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled thread" : trimmed
    }
}

extension [BotTask] {
    /// The soonest still-future timed snooze in a list, nil when nothing is
    /// scheduled to wake: 0 sleeps until activity and never ticks, and a
    /// timestamp already in the past has nothing left to wait for. Pure, so
    /// a list can re-render on the clock rather than waiting for a snapshot.
    public func nextSnoozeExpiry(now: Date = Date()) -> Double? {
        let nowMs = now.timeIntervalSince1970 * 1_000
        return compactMap { task -> Double? in
            guard let until = task.snoozedUntil, until > 0, until > nowMs else { return nil }
            return until
        }.min()
    }
}

extension Bot {
    /// Older computers have one conversation but no task metadata. The
    /// thread lists, and a compact row's status, stand this in for it.
    var legacyThread: BotTask {
        BotTask(
            threadId: threadId, title: "", createdAt: createdAt,
            modelSelection: modelSelection, busy: busy, waitingOnTeammate: waitingOnTeammate,
            unread: unread,
            approvalMode: approvalMode, autoApprove: autoApprove, alwaysAllow: alwaysAllow
        )
    }

    /// Within every group, pinned threads come first and the rest follow
    /// the newest update. A folder rises with the thread of its that sits
    /// highest in that order, the same way the desktop sidebar does; saved
    /// folder order only breaks a tie. Unfiled threads stay after the
    /// folders. Attention stays on the row and does not change this order.
    /// `attentionOrderedTasks` keeps attention order for Updates and Live
    /// Activity. Search keeps saved folder order.
    /// A folder-name search keeps all of that folder's visible threads,
    /// in relevance order rather than attention tiers.
    ///
    /// Threads a bot closed, the person archived, or the person snoozed are
    /// folded away by default, the way the desktop sidebar folds them: a PM
    /// bot that opened ten helper threads and closed them must not leave ten
    /// rows behind. They are never gone — a search or `includingClosed`
    /// (the manage sheet) lists them, and a folded thread that is working,
    /// unread, or open here stays in the list. An archived thread folds away
    /// with the same attention override: a working or waiting archived
    /// thread resurfaces. A snoozed thread folds the same way: the sentinel
    /// sleeps until activity and a timestamp only while its clock still runs.
    /// - Parameter queuedThreadIds: threads holding a queued send, from the
    ///   client's queue state. A closed or archived thread with a held send
    ///   stays in the list the way a running one does — activity strings
    ///   never say this, because the harness reports queues out-of-band.
    public func threadGroups(
        matching query: String = "",
        includingClosed: Bool = false,
        queuedThreadIds: Set<String> = []
    ) -> [BotThreadGroup] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let threads: [BotTask]
        if tasks == nil {
            // Older computers have one conversation but no task metadata.
            // An explicitly empty modern list must stay empty.
            threads = [legacyThread]
        } else if includingClosed || !search.isEmpty {
            threads = visibleTasks
        } else {
            threads = visibleTasks.filter { task in
                task.pinned == true
                    || !(task.isClosed || task.isArchived || task.isSnoozed())
                    || task.demandsAttention(queued: queuedThreadIds.contains(task.threadId))
                    || task.threadId == threadId
            }
        }
        let ordered = threadsInListOrder(threads)

        var projectsByID: [String: BotProject] = [:]
        var folders: [BotProject] = []
        for project in projects ?? [] where projectsByID[project.id] == nil {
            projectsByID[project.id] = project
            if !search.isEmpty { folders.append(project) }
        }
        var filed: [String: [BotTask]] = [:]
        var unfiled: [BotTask] = []
        for task in ordered {
            guard let id = task.projectId, let project = projectsByID[id] else {
                unfiled.append(task)
                continue
            }
            if search.isEmpty && filed[id] == nil { folders.append(project) }
            filed[id, default: []].append(task)
        }
        var groups = folders.compactMap { project -> BotThreadGroup? in
            guard let tasks = filed[project.id] else { return nil }
            return BotThreadGroup(project: project, tasks: tasks)
        }
        if !unfiled.isEmpty {
            groups.append(BotThreadGroup(project: nil, tasks: unfiled))
        }

        guard !search.isEmpty else { return groups }
        return groups.compactMap { group in
            if group.project?.name.localizedStandardContains(search) == true { return group }
            let matches = group.tasks.filter { $0.displayTitle.localizedStandardContains(search) }
            return matches.isEmpty ? nil : BotThreadGroup(project: group.project, tasks: matches)
        }
    }

    /// Attention outranks recency within a bot: waiting-on-you needs the
    /// person most, then working/busy, then queued, then unread. A held send
    /// is client state, so it ranks in the queued tier the way the wire
    /// value does. The thread being looked at rides just above the idle
    /// tail; idle threads keep stored order. Mirrors the desktop's
    /// attentionRank so the tree and the manage sheet agree on what sits on
    /// top; searches keep relevance order, as on desktop and Android.
    private func attentionRank(_ task: BotTask, queued: Bool) -> Int {
        if task.activity == "waiting-on-you" { return 0 }
        if task.busy == true || task.activity == "working" { return 1 }
        if task.activity == "queued" || queued { return 2 }
        if task.unread == true { return 3 }
        if task.threadId == threadId { return 4 }
        return 5
    }

    /// The bell, Updates, and Live Activity stay on attention order. The
    /// thread tree uses `threadsInListOrder` instead.
    public func attentionOrderedTasks(queuedThreadIds: Set<String> = []) -> [BotTask] {
        attentionOrderedTasks(queuedThreadIds: queuedThreadIds, including: { _ in true })
    }

    func attentionOrderedTasks(queuedThreadIds: Set<String>, including include: (BotTask) -> Bool) -> [BotTask] {
        let threads = (tasks ?? [legacyThread]).filter { task in
            guard task.routineRunId == nil, include(task) else { return false }
            return !(task.isClosed || task.isArchived)
                || task.demandsAttention(queued: queuedThreadIds.contains(task.threadId))
                || task.threadId == threadId
        }
        return threads.sorted { lhs, rhs in
            let left = attentionRank(lhs, queued: queuedThreadIds.contains(lhs.threadId))
            let right = attentionRank(rhs, queued: queuedThreadIds.contains(rhs.threadId))
            return left < right
        }
    }
}
