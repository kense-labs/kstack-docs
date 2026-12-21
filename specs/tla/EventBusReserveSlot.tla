---- MODULE EventBusReserveSlot ----
EXTENDS Naturals
\* Formal safety model of two-phase SSE slot reservation before flushing HTTP 200 headers
\* (`adapters/kstack/src/infrastructure/event_bus.k` + `adapters/kstack/src/application/rest_api_v1.k`).

CONSTANTS MaxSlots

VARIABLES
  reserved,
  active,
  headersFlushedWithoutSlot

vars == <<reserved, active, headersFlushedWithoutSlot>>

TypeOK ==
  /\ reserved \in 0..(MaxSlots + 1)
  /\ active \in 0..(MaxSlots + 1)
  /\ headersFlushedWithoutSlot \in BOOLEAN

Init ==
  /\ reserved = 0
  /\ active = 0
  /\ headersFlushedWithoutSlot = FALSE

ReserveSlot ==
  /\ reserved + active < MaxSlots
  /\ reserved' = reserved + 1
  /\ UNCHANGED <<active, headersFlushedWithoutSlot>>

FlushHeadersAndActivate ==
  /\ reserved > 0
  /\ reserved' = reserved - 1
  /\ active' = active + 1
  /\ UNCHANGED <<headersFlushedWithoutSlot>>

CancelReservation ==
  /\ reserved > 0
  /\ reserved' = reserved - 1
  /\ UNCHANGED <<active, headersFlushedWithoutSlot>>

DisconnectActive ==
  /\ active > 0
  /\ active' = active - 1
  /\ UNCHANGED <<reserved, headersFlushedWithoutSlot>>

Next ==
  \/ ReserveSlot
  \/ FlushHeadersAndActivate
  \/ CancelReservation
  \/ DisconnectActive

Spec == Init /\ [][Next]_vars

NoHeaderThen503Corruption == ~headersFlushedWithoutSlot
TotalSlotsBounded == (reserved + active) <= MaxSlots
====
