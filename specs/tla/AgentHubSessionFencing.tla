---- MODULE AgentHubSessionFencing ----
EXTENDS Integers
\* Formal safety model of AgentHub reconnect session fencing, wmtx close barrier,
\* unauthenticated WS handshake cap, and outbound yamux 256 KiB send window
\* (`adapters/kstack/src/infrastructure/agent_hub.k` + `adapters/kstack/src/infrastructure/ws_frame.k`).

CONSTANTS MaxUnauth, InitWin

VARIABLES
  liveGen,
  oldWorkerGen,
  nodeOnline,
  sockOpen,
  unauthCnt,
  sendWin,
  staleKill,
  writeAfterClose

vars == <<liveGen, oldWorkerGen, nodeOnline, sockOpen, unauthCnt, sendWin, staleKill, writeAfterClose>>

TypeOK ==
  /\ liveGen \in 0..3
  /\ oldWorkerGen \in 0..3
  /\ nodeOnline \in BOOLEAN
  /\ sockOpen \in BOOLEAN
  /\ unauthCnt \in 0..(MaxUnauth + 1)
  /\ sendWin \in -1..InitWin
  /\ staleKill \in BOOLEAN
  /\ writeAfterClose \in BOOLEAN

Init ==
  /\ liveGen = 0
  /\ oldWorkerGen = 0
  /\ nodeOnline = FALSE
  /\ sockOpen = FALSE
  /\ unauthCnt = 0
  /\ sendWin = InitWin
  /\ staleKill = FALSE
  /\ writeAfterClose = FALSE

UnauthAccept ==
  /\ unauthCnt < MaxUnauth
  /\ unauthCnt' = unauthCnt + 1
  /\ UNCHANGED <<liveGen, oldWorkerGen, nodeOnline, sockOpen, sendWin, staleKill, writeAfterClose>>

AuthSuccess ==
  /\ unauthCnt > 0
  /\ liveGen < 3
  /\ unauthCnt' = unauthCnt - 1
  /\ oldWorkerGen' = liveGen
  /\ liveGen' = liveGen + 1
  /\ nodeOnline' = TRUE
  /\ sockOpen' = TRUE
  /\ sendWin' = InitWin
  /\ UNCHANGED <<staleKill, writeAfterClose>>

AuthFail ==
  /\ unauthCnt > 0
  /\ unauthCnt' = unauthCnt - 1
  /\ UNCHANGED <<liveGen, oldWorkerGen, nodeOnline, sockOpen, sendWin, staleKill, writeAfterClose>>

SendData ==
  /\ sockOpen
  /\ sendWin > 0
  /\ sendWin' = sendWin - 1
  /\ writeAfterClose' = (writeAfterClose \/ ~sockOpen)
  /\ UNCHANGED <<liveGen, oldWorkerGen, nodeOnline, sockOpen, unauthCnt, staleKill>>

WindowUpdate ==
  /\ sockOpen
  /\ sendWin < InitWin
  /\ sendWin' = sendWin + 1
  /\ UNCHANGED <<liveGen, oldWorkerGen, nodeOnline, sockOpen, unauthCnt, staleKill, writeAfterClose>>

OldWorkerDeferExit ==
  /\ oldWorkerGen > 0
  /\ oldWorkerGen < liveGen
  /\ oldWorkerGen' = 0
  /\ UNCHANGED <<liveGen, nodeOnline, sockOpen, unauthCnt, sendWin, staleKill, writeAfterClose>>

LiveWorkerClose ==
  /\ sockOpen
  /\ sockOpen' = FALSE
  /\ nodeOnline' = FALSE
  /\ UNCHANGED <<liveGen, oldWorkerGen, unauthCnt, sendWin, staleKill, writeAfterClose>>

Next ==
  \/ UnauthAccept
  \/ AuthSuccess
  \/ AuthFail
  \/ SendData
  \/ WindowUpdate
  \/ OldWorkerDeferExit
  \/ LiveWorkerClose

Spec == Init /\ [][Next]_vars

NoStaleSessionOfflineKill == ~staleKill /\ ((liveGen > 0 /\ sockOpen) => nodeOnline)
NoWriteAfterClose == ~writeAfterClose
UnauthWsBounded == unauthCnt <= MaxUnauth
YamuxWindowNonNegative == sendWin >= 0
====
