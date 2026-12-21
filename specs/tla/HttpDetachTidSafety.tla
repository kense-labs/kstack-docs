---- MODULE HttpDetachTidSafety ----
EXTENDS Naturals
\* Formal safety model of per-(thread_id, fd) detach ownership in `http_runtime.k`
\* under concurrent OS file-descriptor reuse across HTTP worker threads.

VARIABLES
  w1OwnsFd,       \* Worker 1 currently holds fd 42 in its active step
  w2OwnsFd,       \* Worker 2 currently holds reused fd 42
  bgOwnsFd,       \* Background detached thread owns fd 42
  detSlotTid,     \* 0 = empty, 1 = (tid1, fd42), 2 = (tid2, fd42)
  doubleClose,
  crossSteal

vars == <<w1OwnsFd, w2OwnsFd, bgOwnsFd, detSlotTid, doubleClose, crossSteal>>

TypeOK ==
  /\ w1OwnsFd \in BOOLEAN
  /\ w2OwnsFd \in BOOLEAN
  /\ bgOwnsFd \in BOOLEAN
  /\ detSlotTid \in {0, 1, 2}
  /\ doubleClose \in BOOLEAN
  /\ crossSteal \in BOOLEAN

Init ==
  /\ w1OwnsFd = TRUE
  /\ w2OwnsFd = FALSE
  /\ bgOwnsFd = FALSE
  /\ detSlotTid = 0
  /\ doubleClose = FALSE
  /\ crossSteal = FALSE

W1MarkDetached ==
  /\ w1OwnsFd
  /\ detSlotTid = 0
  /\ detSlotTid' = 1
  /\ bgOwnsFd' = TRUE
  /\ UNCHANGED <<w1OwnsFd, w2OwnsFd, doubleClose, crossSteal>>

BgClosesFd ==
  /\ bgOwnsFd
  /\ bgOwnsFd' = FALSE
  /\ UNCHANGED <<w1OwnsFd, w2OwnsFd, detSlotTid, doubleClose, crossSteal>>

W2AcceptsReusedFd ==
  /\ ~bgOwnsFd
  /\ ~w2OwnsFd
  /\ w2OwnsFd' = TRUE
  /\ UNCHANGED <<w1OwnsFd, bgOwnsFd, detSlotTid, doubleClose, crossSteal>>

W2TakeDetachedAndCleanup ==
  /\ w2OwnsFd
  /\ LET matched == (detSlotTid = 2)
     IN  /\ crossSteal' = (crossSteal \/ (matched /\ detSlotTid = 1))
         /\ detSlotTid' = IF matched THEN 0 ELSE detSlotTid
         /\ w2OwnsFd' = FALSE
         /\ UNCHANGED <<w1OwnsFd, bgOwnsFd, doubleClose>>

W1TakeDetachedAndCleanup ==
  /\ w1OwnsFd
  /\ LET matched == (detSlotTid = 1)
     IN  /\ doubleClose' = (doubleClose \/ (~matched /\ bgOwnsFd))
         /\ detSlotTid' = IF matched THEN 0 ELSE detSlotTid
         /\ w1OwnsFd' = FALSE
         /\ UNCHANGED <<w2OwnsFd, bgOwnsFd, crossSteal>>

Done ==
  /\ ~w1OwnsFd
  /\ ~w2OwnsFd
  /\ ~bgOwnsFd
  /\ UNCHANGED vars

Next ==
  \/ W1MarkDetached
  \/ BgClosesFd
  \/ W2AcceptsReusedFd
  \/ W2TakeDetachedAndCleanup
  \/ W1TakeDetachedAndCleanup
  \/ Done

Spec == Init /\ [][Next]_vars

NoDoubleClose == ~doubleClose
NoCrossWorkerSteal == ~crossSteal
====
