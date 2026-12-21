---- MODULE WakeSingleFlightWaiters ----
EXTENDS Naturals
\* Formal safety model of multi-waiter wake-on-request single-flight protocol
\* (`adapters/kstack/src/infrastructure/serving_ops.k: ensure_awake_for_request`).

VARIABLES
  sleepState,     \* "sleeping", "waking", "awake"
  w1State,        \* "idle", "waiting", "done", "timeout"
  w2State,        \* "idle", "waiting", "done", "timeout"
  wakeCount,
  badRevert

vars == <<sleepState, w1State, w2State, wakeCount, badRevert>>

TypeOK ==
  /\ sleepState \in {"sleeping", "waking", "awake"}
  /\ w1State \in {"idle", "waiting", "done", "timeout"}
  /\ w2State \in {"idle", "waiting", "done", "timeout"}
  /\ wakeCount \in 0..2
  /\ badRevert \in BOOLEAN

Init ==
  /\ sleepState = "sleeping"
  /\ w1State = "idle"
  /\ w2State = "idle"
  /\ wakeCount = 0
  /\ badRevert = FALSE

W1ClaimWake ==
  /\ w1State = "idle"
  /\ sleepState = "sleeping"
  /\ sleepState' = "waking"
  /\ w1State' = "waiting"
  /\ wakeCount' = wakeCount + 1
  /\ UNCHANGED <<w2State, badRevert>>

W2JoinWaking ==
  /\ w2State = "idle"
  /\ sleepState = "waking"
  /\ w2State' = "waiting"
  /\ UNCHANGED <<sleepState, w1State, wakeCount, badRevert>>

EngineReady ==
  /\ sleepState = "waking"
  /\ (w1State = "waiting" \/ w2State = "waiting")
  /\ sleepState' = "awake"
  /\ UNCHANGED <<w1State, w2State, wakeCount, badRevert>>

W1ObserveAwake ==
  /\ w1State = "waiting"
  /\ sleepState = "awake"
  /\ w1State' = "done"
  /\ UNCHANGED <<sleepState, w2State, wakeCount, badRevert>>

W2ObserveAwake ==
  /\ w2State = "waiting"
  /\ sleepState = "awake"
  /\ w2State' = "done"
  /\ UNCHANGED <<sleepState, w1State, wakeCount, badRevert>>

W1Timeout ==
  /\ w1State = "waiting"
  /\ sleepState # "awake"
  /\ LET otherWaiting == (w2State = "waiting")
         willRevert   == (sleepState = "waking") /\ ~otherWaiting
     IN  /\ w1State' = "timeout"
         /\ sleepState' = IF willRevert THEN "sleeping" ELSE sleepState
         /\ badRevert' = (badRevert \/ (willRevert /\ otherWaiting))
         /\ UNCHANGED <<w2State, wakeCount>>

W2Timeout ==
  /\ w2State = "waiting"
  /\ sleepState # "awake"
  /\ LET otherWaiting == (w1State = "waiting")
         willRevert   == (sleepState = "waking") /\ ~otherWaiting
     IN  /\ w2State' = "timeout"
         /\ sleepState' = IF willRevert THEN "sleeping" ELSE sleepState
         /\ badRevert' = (badRevert \/ (willRevert /\ otherWaiting))
         /\ UNCHANGED <<w1State, wakeCount>>

Done ==
  /\ w1State \in {"done", "timeout"}
  /\ w2State \in {"idle", "done", "timeout"}
  /\ UNCHANGED vars

Next ==
  \/ W1ClaimWake
  \/ W2JoinWaking
  \/ EngineReady
  \/ W1ObserveAwake
  \/ W2ObserveAwake
  \/ W1Timeout
  \/ W2Timeout
  \/ Done

Spec == Init /\ [][Next]_vars

SingleFlightWakeTrigger == wakeCount <= 1
NeverRevertWithActiveWaiter == ~badRevert
AwakeWaiterConsistency == (sleepState = "sleeping") => (w1State # "waiting" /\ w2State # "waiting")
====
