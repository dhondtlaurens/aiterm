import Foundation

public extension TaskRow {
    /// A driven task's row: the Operator's line and the status, mark and "needs you" that go with it. A paused row
    /// draws the pause sign and is idle; the row needs you only while it needs input (a question, blocked, or its
    /// worker asking), never for a turn its worker ended, which is the Operator's to read.
    func presentingOperator(task: TaskItem, state: AppState, act: String?,
                            mergeWait: MergeWaitStatus? = nil, workerQuestions: [String] = [],
                            operatorBlocked: Bool = false, approvedDecisions: Set<String> = [],
                            calendar: Calendar = .autoupdatingCurrent) -> TaskRow {
        guard task.isUnderOperator else { return self }
        var row = self, paused = false
        row.presentLine(task: task, state: state, act: act, mergeWait: mergeWait, workerQuestions: workerQuestions,
                        operatorBlocked: operatorBlocked, approvedDecisions: approvedDecisions,
                        calendar: calendar, paused: &paused)
        row.mark = TaskRowMark(status: row.status, line: row.operatorLine, paused: paused)
        row.needsYou = row.status == .needsInput
        row.finished = task.signalTask?.isFinished == true
        return row
    }

    private mutating func presentLine(task: TaskItem, state: AppState, act: String?, mergeWait: MergeWaitStatus?,
                                      workerQuestions: [String], operatorBlocked: Bool,
                                      approvedDecisions: Set<String>,
                                      calendar: Calendar, paused pauseSign: inout Bool) {
        guard let record = task.signalTask else { return }
        let busy = [.working, .background].contains(status)
        let paused = state.operatorSession?.paused == true || state.signal(id: record.current.signal)?.enabled == false
        let questions = state.currentOperatorQuestions.filter { $0.task == task.id && !approvedDecisions.contains($0.id) }
        if status == .needsInput { return }
        // A finished task is past pausing; one whose closeout is outstanding is what the pause holds.
        if paused && !busy && !record.isFinished { operatorLine = .paused; pauseSign = true; status = .idle }
        else if let question = questions.first {
            let extra = workerQuestions.isEmpty ? ""
                : (operatorBlocked ? "\n\nOther worker waiting while the Operator cannot be woken:\n"
                   : "\n\nOther worker waiting:\n") + workerQuestions.joined(separator: "\n\n")
            operatorLine = OperatorLine("waiting on you", look: .needsYou, tooltip: question.text + extra); status = .needsInput
        } else if let act {
            operatorLine = OperatorLine("Operator " + act, look: .acting); status = .working
        } else {
            switch record.phase {
            case .launching:
                // A held launch says why in its tooltip: its Done trigger could not be read yet.
                operatorLine = OperatorLine("starting its worker", look: .acting, tooltip: record.blockedReason); status = .working
            case .choosing:
                // The Operator's turn, never the person's: the acting look, counted as work.
                let projectOnly = (record.choosableRows?.count ?? 0) == 1 && (record.candidateProjects?.count ?? 0) > 1
                operatorLine = OperatorLine("Operator choosing " + (projectOnly ? "its project" : "its agent"), look: .acting)
                status = .working
            case .working:
                // Confirmed worker questions surface even while a sibling worker tab is busy or while the Operator
                // wake is blocked, without conflating them with an approved/referred native user decision.
                if !workerQuestions.isEmpty {
                    let count = workerQuestions.count
                    let prefix = count == 1 ? "worker asked" : "\(count) workers asked"
                    let combined = workerQuestions.joined(separator: "\n\n")
                    if operatorBlocked {
                        operatorLine = OperatorLine(prefix + " · wake blocked", look: .issue,
                                                    tooltip: "Worker question waiting while the Operator cannot be woken:\n" + combined)
                    } else {
                        operatorLine = OperatorLine(prefix, look: .quiet,
                                                    tooltip: "Worker question waiting for the Operator:\n" + combined)
                    }
                    if !busy { status = .waiting }
                }
                // A prolonged automatic-merge wait (Oracle timeout/veto/off, host refusal/error, pending merge/hand-back)
                // surfaces even while the stage is still in `.working` (and even if its idle worker window was closed),
                // so merge stalls never hide behind "worker done" or "window closed".
                else if !busy, let mergeWait, mergeWait.surfacesWhileWorking {
                    operatorLine = .waiting(for: record.current.configuration.done, facts: record.waitingOn,
                                            request: task.mr?.reference, mergeWait: mergeWait, calendar: calendar)
                    status = .waiting
                } else if task.windowId == nil && task.firstWorkerConversation != nil {
                    operatorLine = .windowClosed; status = .idle
                }
                // Every worker ended its turn and the Operator does nothing yet: the turn is the Operator's to read,
                // so no done ring, and nothing runs, so no spinner either.
                else if !busy { operatorLine = .workerDone; status = .waiting }
            case .watching:
                operatorLine = .waiting(for: record.current.configuration.done, facts: record.waitingOn,
                                        request: task.mr?.reference, mergeWait: mergeWait, calendar: calendar)
                if !busy { status = .waiting }
            case .blocked:
                operatorLine = OperatorLine("blocked", look: .needsYou, tooltip: record.blockedReason ?? "Open its window to inspect it.")
                status = .needsInput
            case .done, .archived:
                operatorLine = OperatorLine("done", look: .ended); if !busy { status = .idle }
            }
        }
    }
}
