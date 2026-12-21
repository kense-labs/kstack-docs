---- MODULE KStackRbacAdminBoundary ----
EXTENDS Naturals
\* Formal safety model of KStack RBAC admin/write/read boundary across Kense-native,
\* Go-migrated, standalone, and multi-user deployments (`rest_api_v1.k` + `platform_token.k`).

VARIABLES
  dbMode,         \* "native_single", "native_multi", "go_migrated", "standalone", "strict"
  actorRole,      \* "admin", "member"
  tokenScope,     \* "none", "read", "write", "admin"
  routeKind,      \* "read", "write", "admin"
  granted,
  escalationViolation,
  tokenScopeViolation

vars == <<dbMode, actorRole, tokenScope, routeKind, granted, escalationViolation, tokenScopeViolation>>

TypeOK ==
  /\ dbMode \in {"native_single", "native_multi", "go_migrated", "standalone", "strict"}
  /\ actorRole \in {"admin", "member"}
  /\ tokenScope \in {"none", "read", "write", "admin"}
  /\ routeKind \in {"read", "write", "admin"}
  /\ granted \in BOOLEAN
  /\ escalationViolation \in BOOLEAN
  /\ tokenScopeViolation \in BOOLEAN

EffectiveAdmin(m, r) ==
  (r = "admin") \/ (m = "native_single")

TokenSatisfies(ts, rk) ==
  \/ ts = "none"
  \/ ts = "admin"
  \/ (ts = "write" /\ rk \in {"read", "write"})
  \/ (ts = "read" /\ rk = "read")

Init ==
  /\ dbMode \in {"native_single", "native_multi", "go_migrated", "standalone", "strict"}
  /\ actorRole \in {"admin", "member"}
  /\ tokenScope \in {"none", "read", "write", "admin"}
  /\ routeKind = "read"
  /\ granted = FALSE
  /\ escalationViolation = FALSE
  /\ tokenScopeViolation = FALSE

CheckRequest(rk) ==
  LET roleOk == (rk # "admin") \/ EffectiveAdmin(dbMode, actorRole)
      tokOk  == TokenSatisfies(tokenScope, rk)
      allow  == roleOk /\ tokOk
      badEsc == allow /\ (rk = "admin") /\ (actorRole # "admin") /\ (dbMode # "native_single")
      badTok == allow /\ ((tokenScope = "read" /\ rk # "read") \/ (tokenScope = "write" /\ rk = "admin"))
  IN  /\ routeKind' = rk
      /\ granted' = allow
      /\ escalationViolation' = (escalationViolation \/ badEsc)
      /\ tokenScopeViolation' = (tokenScopeViolation \/ badTok)
      /\ UNCHANGED <<dbMode, actorRole, tokenScope>>

Next ==
  \/ CheckRequest("read")
  \/ CheckRequest("write")
  \/ CheckRequest("admin")

Spec == Init /\ [][Next]_vars

NoNonAdminPrivilegeEscalation == ~escalationViolation
NoTokenScopeBypass == ~tokenScopeViolation
====
