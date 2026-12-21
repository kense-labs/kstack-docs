---- MODULE BatchCheckpointIdempotency ----
EXTENDS Naturals
\* Formal safety model of crash-resumable batch queue checkpointing & cancellation
\* (`adapters/kstack/src/infrastructure/batch_worker.k`).

CONSTANTS TotalLines

VARIABLES
  status,         \* "validating", "in_progress", "cancelling", "cancelled", "completed"
  workerRunning,  \* TRUE while active worker thread holds this batch
  checkpoint,     \* persisted completed+failed count in SQLite
  cursor,         \* in-memory line cursor of active worker
  executed,       \* function 1..TotalLines -> 0..2 execution counts
  duplicateExec,
  falseCompleted

vars == <<status, workerRunning, checkpoint, cursor, executed, duplicateExec, falseCompleted>>

TypeOK ==
  /\ status \in {"validating", "in_progress", "cancelling", "cancelled", "completed"}
  /\ workerRunning \in BOOLEAN
  /\ checkpoint \in 0..TotalLines
  /\ cursor \in 0..TotalLines
  /\ executed \in [1..TotalLines -> 0..2]
  /\ duplicateExec \in BOOLEAN
  /\ falseCompleted \in BOOLEAN

Init ==
  /\ status = "validating"
  /\ workerRunning = FALSE
  /\ checkpoint = 0
  /\ cursor = 0
  /\ executed = [i \in 1..TotalLines |-> 0]
  /\ duplicateExec = FALSE
  /\ falseCompleted = FALSE

StartOrResume ==
  /\ ~workerRunning
  /\ status \in {"validating", "in_progress"}
  /\ workerRunning' = TRUE
  /\ status' = "in_progress"
  /\ cursor' = checkpoint
  /\ UNCHANGED <<checkpoint, executed, duplicateExec, falseCompleted>>

ProcessNextLine ==
  /\ workerRunning
  /\ status = "in_progress"
  /\ cursor < TotalLines
  /\ LET idx == cursor + 1
         cnt == executed[idx] + 1
     IN  /\ executed' = [executed EXCEPT ![idx] = IF cnt <= 2 THEN cnt ELSE 2]
         /\ duplicateExec' = (duplicateExec \/ (cnt > 1))
         /\ cursor' = idx
         /\ checkpoint' = idx
         /\ UNCHANGED <<status, workerRunning, falseCompleted>>

ShutdownInterrupt ==
  /\ workerRunning
  /\ status = "in_progress"
  /\ cursor < TotalLines
  \* Keep status='in_progress' on shutdown (never falsely mark 'completed')
  /\ workerRunning' = FALSE
  /\ cursor' = 0
  /\ UNCHANGED <<status, checkpoint, executed, duplicateExec, falseCompleted>>

RequestCancel ==
  /\ status \in {"validating", "in_progress"}
  /\ status' = "cancelling"
  /\ UNCHANGED <<workerRunning, checkpoint, cursor, executed, duplicateExec, falseCompleted>>

FinishCancelled ==
  /\ status = "cancelling"
  /\ status' = "cancelled"
  /\ workerRunning' = FALSE
  /\ UNCHANGED <<checkpoint, cursor, executed, duplicateExec, falseCompleted>>

FinishCompleted ==
  /\ workerRunning
  /\ status = "in_progress"
  /\ cursor = TotalLines
  /\ status' = "completed"
  /\ workerRunning' = FALSE
  /\ falseCompleted' = (falseCompleted \/ (checkpoint < TotalLines))
  /\ UNCHANGED <<checkpoint, cursor, executed, duplicateExec>>

Done ==
  /\ status \in {"completed", "cancelled"}
  /\ UNCHANGED vars

Next ==
  \/ StartOrResume
  \/ ProcessNextLine
  \/ ShutdownInterrupt
  \/ RequestCancel
  \/ FinishCancelled
  \/ FinishCompleted
  \/ Done

Spec == Init /\ [][Next]_vars

NoDuplicateLineExecution == ~duplicateExec
NeverFalselyCompleted == ~falseCompleted /\ ((status = "completed") => (checkpoint = TotalLines))
====
