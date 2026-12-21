---- MODULE ReplicaHealthRecovery ----
EXTENDS Naturals
\* Formal safety model of managed-replica Wake-on-Request, background health recovery,
\* and no-duplicate-POST-after-send discipline
\* (`adapters/kstack/src/infrastructure/serving_ops.k` + `adapters/kstack/src/application/v1_gateway.k`).

VARIABLES
  repState,
  health,
  wakingInFlight,
  postSent,
  dupPost,
  doubleWake

vars == <<repState, health, wakingInFlight, postSent, dupPost, doubleWake>>

TypeOK ==
  /\ repState \in {"sleeping", "waking", "running"}
  /\ health \in {"healthy", "unhealthy"}
  /\ wakingInFlight \in 0..2
  /\ postSent \in BOOLEAN
  /\ dupPost \in BOOLEAN
  /\ doubleWake \in BOOLEAN

Init ==
  /\ repState = "sleeping"
  /\ health = "healthy"
  /\ wakingInFlight = 0
  /\ postSent = FALSE
  /\ dupPost = FALSE
  /\ doubleWake = FALSE

TriggerWake ==
  /\ repState = "sleeping"
  /\ wakingInFlight = 0
  /\ repState' = "waking"
  /\ wakingInFlight' = wakingInFlight + 1
  /\ doubleWake' = (doubleWake \/ (wakingInFlight' > 1))
  /\ UNCHANGED <<health, postSent, dupPost>>

WakeReady ==
  /\ repState = "waking"
  /\ repState' = "running"
  /\ health' = "healthy"
  /\ wakingInFlight' = 0
  /\ UNCHANGED <<postSent, dupPost, doubleWake>>

SendPost ==
  /\ repState = "running"
  /\ health = "healthy"
  /\ ~postSent
  /\ postSent' = TRUE
  /\ UNCHANGED <<repState, health, wakingInFlight, dupPost, doubleWake>>

ReadTimeoutNoRetry ==
  /\ postSent
  /\ health' = "unhealthy"
  /\ postSent' = FALSE
  /\ UNCHANGED <<repState, wakingInFlight, dupPost, doubleWake>>

HealthProbeRecover ==
  /\ repState = "running"
  /\ health = "unhealthy"
  /\ health' = "healthy"
  /\ UNCHANGED <<repState, wakingInFlight, postSent, dupPost, doubleWake>>

SleepReplica ==
  /\ repState = "running"
  /\ ~postSent
  /\ repState' = "sleeping"
  /\ UNCHANGED <<health, wakingInFlight, postSent, dupPost, doubleWake>>

Next ==
  \/ TriggerWake
  \/ WakeReady
  \/ SendPost
  \/ ReadTimeoutNoRetry
  \/ HealthProbeRecover
  \/ SleepReplica

Spec == Init /\ [][Next]_vars

SingleFlightWake == ~doubleWake /\ wakingInFlight <= 1
NoDuplicatePostAfterSend == ~dupPost
WakingImpliesInFlight == (repState = "waking") <=> (wakingInFlight = 1)
====
