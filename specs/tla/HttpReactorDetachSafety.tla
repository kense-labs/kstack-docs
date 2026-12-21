---- MODULE HttpReactorDetachSafety ----
EXTENDS Naturals
\* Formal safety model of HTTP reactor FD park/evict/detach lifecycle
\* (`adapters/kstack/src/infrastructure/http_runtime.k`).

CONSTANTS MaxDetached

VARIABLES
  fdState,
  parkedBytes,
  pActive,
  detachedCnt,
  crossBleed,
  prematureClose

vars == <<fdState, parkedBytes, pActive, detachedCnt, crossBleed, prematureClose>>

TypeOK ==
  /\ fdState \in {"closed", "open", "detached"}
  /\ parkedBytes \in 0..2
  /\ pActive \in 0..1
  /\ detachedCnt \in 0..(MaxDetached + 1)
  /\ crossBleed \in BOOLEAN
  /\ prematureClose \in BOOLEAN

Init ==
  /\ fdState = "closed"
  /\ parkedBytes = 0
  /\ pActive = 0
  /\ detachedCnt = 0
  /\ crossBleed = FALSE
  /\ prematureClose = FALSE

AcceptReuse ==
  /\ fdState = "closed"
  /\ fdState' = "open"
  /\ crossBleed' = (crossBleed \/ (parkedBytes > 0))
  /\ UNCHANGED <<parkedBytes, pActive, detachedCnt, prematureClose>>

ParkPartial ==
  /\ fdState = "open"
  /\ parkedBytes < 2
  /\ parkedBytes' = parkedBytes + 1
  /\ pActive' = 1
  /\ UNCHANGED <<fdState, detachedCnt, crossBleed, prematureClose>>

EvictOrTimeout ==
  /\ fdState = "open"
  /\ fdState' = "closed"
  /\ parkedBytes' = 0
  /\ pActive' = 0
  /\ UNCHANGED <<detachedCnt, crossBleed, prematureClose>>

MarkDetached ==
  /\ fdState = "open"
  /\ detachedCnt < MaxDetached
  /\ fdState' = "detached"
  /\ parkedBytes' = 0
  /\ pActive' = 0
  /\ detachedCnt' = detachedCnt + 1
  /\ UNCHANGED <<crossBleed, prematureClose>>

OtherConnDetach ==
  /\ detachedCnt < MaxDetached
  /\ detachedCnt' = detachedCnt + 1
  /\ UNCHANGED <<fdState, parkedBytes, pActive, crossBleed, prematureClose>>

WorkerCleanupAfterStep ==
  /\ fdState = "detached"
  /\ prematureClose' = (prematureClose \/ (detachedCnt = 0))
  /\ UNCHANGED <<fdState, parkedBytes, pActive, detachedCnt, crossBleed>>

DetachedOwnerClose ==
  /\ fdState = "detached"
  /\ detachedCnt > 0
  /\ fdState' = "closed"
  /\ detachedCnt' = detachedCnt - 1
  /\ UNCHANGED <<parkedBytes, pActive, crossBleed, prematureClose>>

Next ==
  \/ AcceptReuse
  \/ ParkPartial
  \/ EvictOrTimeout
  \/ MarkDetached
  \/ OtherConnDetach
  \/ WorkerCleanupAfterStep
  \/ DetachedOwnerClose

Spec == Init /\ [][Next]_vars

NoCrossConnBleed == ~crossBleed
NoPrematureDetachedClose == ~prematureClose
DetachTableBounded == detachedCnt <= MaxDetached
ClosedHasNoParked == (fdState = "closed") => (pActive = 0)
====
