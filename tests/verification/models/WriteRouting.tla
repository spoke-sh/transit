-------------------------- MODULE WriteRouting --------------------------
EXTENDS Naturals, Sequences, FiniteSets
\* One catalog/principal. The caller index names an immutable staged proposal,
\* including its data operation, object and definition. Queue and DDL use the
\* split path even when a Table may combine acceptance and completion.
CONSTANTS Scenario, Combined, CheckScope, CheckOriginal, CheckOrder,
          CheckReady, CheckFence, CheckDisclosure, CheckStable, CheckQuota,
          CheckCounts, CheckFingerprint, CheckSerialization

Callers == IF Scenario = "history" THEN 1..3 ELSE 1..2
Account(i) == IF i = 2 /\ Scenario = "accounts" THEN 2 ELSE 1
Token(i) == IF Scenario \in {"history", "distinct", "quota"} THEN i ELSE 1
Key(i) == <<Account(i), Token(i)>>
Target(i) == CASE i = 1 -> "A"
               [] i = 3 -> "DDL"
               [] Scenario = "queue" -> "Queue"
               [] Scenario \in {"same","accounts","policy"} -> "A"
               [] OTHER -> "B"
Joined(i) == Combined /\ Target(i) \in {"A","B"}
Owner(i) == IF Joined(i) THEN Target(i) ELSE "Catalog"
Owners == {Owner(i) : i \in Callers}
Fingerprint(i) == <<Account(i), Target(i)>>
Limit == IF Scenario = "quota" THEN 1 ELSE 3
\* log is the observer's interleaving of separate durable logs. Only a single
\* owner's subsequence is available on its recovery page. No global LSN.
VARIABLES log, claim, directory, remaining, staged, epoch, effects, pending,
          cancelled, buffered, allowed, probe, last
vars == <<log,claim,directory,remaining,staged,epoch,effects,pending,cancelled,
          buffered,allowed,probe,last>>
Accepted == {log[j].caller : j \in DOMAIN log}
Ready == remaining = {}
AccountEntries(i) == {r \in directory : Account(r.caller) = Account(i)}
Known(i) == {r \in directory : Key(i) = Key(r.caller) /\
              (CheckScope \/ Target(i) = Target(r.caller))}
Sequence(i) == 1 + Cardinality(IF CheckOrder THEN AccountEntries(i)
    ELSE {r \in AccountEntries(i) : Owner(r.caller) = Owner(i)})
Tag(action,i) == action \o (CASE i = 1 -> "1" [] i = 2 -> "2" [] OTHER -> "3")
Init == /\ claim = 0
        /\ Scenario \in {"same","tables","queue","accounts","distinct","history","quota","policy"}
        /\ probe = [lost |-> FALSE, later |-> 0, count |-> 0] /\ log = <<>> /\ directory = {} /\ remaining = {}
        /\ epoch = 1 /\ staged = [i \in Callers |-> 0]
        /\ effects = {} /\ pending = {} /\ cancelled = {}
        /\ buffered = "empty" /\ allowed = TRUE /\ last = "Init"

Stage(i) == /\ i \notin {r.caller : r \in directory} /\ staged[i] # epoch
            /\ staged' = [staged EXCEPT ![i] = epoch]
            /\ last' = Tag("Stage",i)
            /\ UNCHANGED <<log,directory,remaining,epoch,effects,pending,cancelled,buffered,allowed>>

Eligible(i) ==
    /\ Ready /\ staged[i] # 0 /\ Known(i) = {}
    /\ CheckFence => staged[i] = epoch
    /\ CheckQuota => Cardinality(AccountEntries(i)) < Limit

\* Hold the admission fence from the last absence check through append.
\* Losing a volatile claim alone accepts nothing. The serialization control
\* lets Catalog admissions ignore a Table claim and exposes the stale check.
SelectTable(i) ==
    /\ Joined(i) /\ claim = 0 /\ Eligible(i)
    /\ claim' = i /\ last' = Tag("Select",i)
    /\ UNCHANGED <<log,directory,remaining,staged,epoch,effects,pending,cancelled,buffered,allowed>>

Admit(i) ==
    LET receipt == [caller |-> i, id |-> Sequence(i), generation |-> staged[i]]
    IN /\ IF Joined(i) THEN claim = i
             ELSE (claim = 0 \/ ~CheckSerialization) /\ Eligible(i)
       /\ claim' = IF Joined(i) THEN 0 ELSE claim
       /\ log' = Append(log,receipt)
       /\ directory' = IF Joined(i) THEN directory ELSE directory \cup {receipt}
       /\ remaining' = IF Joined(i) THEN remaining \cup {Owner(i)} ELSE remaining
       /\ effects' = IF Joined(i) THEN effects \cup {i} ELSE effects
       /\ pending' = IF Joined(i) THEN pending ELSE pending \cup {i}
       /\ last' = Tag("Admit",i)
       /\ UNCHANGED <<staged,epoch,cancelled,buffered,allowed>>

\* An identical resubmission may propose a new data operation. Only the
\* winning reference can be used. Different fingerprints cannot dispatch.
Duplicate(i) ==
    /\ Ready /\ Known(i) # {} /\ allowed
    /\ i \notin {r.caller : r \in directory} /\ staged[i] = epoch
    /\ LET match == \E r \in Known(i) : Fingerprint(i) = Fingerprint(r.caller)
       IN /\ effects' = IF ~CheckOriginal /\ match THEN effects \cup {i} ELSE effects
          /\ last' = IF match \/ ~CheckFingerprint THEN Tag("Duplicate",i) ELSE Tag("Conflict",i)
    /\ UNCHANGED <<log,directory,remaining,staged,epoch,pending,cancelled,buffered,allowed>>

Commit(i) == /\ Ready /\ i \in pending \ (effects \cup cancelled)
             /\ effects' = effects \cup {i} /\ last' = Tag("Commit",i)
             /\ UNCHANGED <<log,directory,remaining,staged,epoch,pending,cancelled,buffered,allowed>>
Settle(i) == /\ Ready /\ i \in pending \cap (effects \cup cancelled)
             /\ pending' = pending \ {i} /\ last' = Tag("Settle",i)
             /\ UNCHANGED <<log,directory,remaining,staged,epoch,effects,cancelled,buffered,allowed>>

\* Lose all volatile indexing and replies. A second interruption during
\* recovery starts from the same checkpoint (empty in this small instance).
Replace == /\ epoch = 1 \/ (~Ready /\ remaining # Owners)
           /\ epoch' = 2 /\ claim' = 0 /\ directory' = {} /\ remaining' = Owners
           /\ buffered' = "empty" /\ last' = "Replace"
           /\ UNCHANGED <<log,staged,effects,pending,cancelled,allowed>>
Rebuild(o) ==
    /\ o \in remaining
    \* The missing-page control treats unavailable A evidence as empty.
    /\ directory' = IF ~CheckReady /\ epoch = 2 /\ o = "A" THEN directory
                     ELSE directory \cup {log[j] : j \in {k \in DOMAIN log : Owner(log[k].caller) = o}}
    /\ remaining' = remaining \ {o} /\ last' = "Rebuild" \o o
    /\ UNCHANGED <<log,epoch,staged,effects,pending,cancelled,buffered,allowed>>

Cancel == /\ Ready /\ 1 \in Accepted \ cancelled
          /\ cancelled' = IF CheckStable /\ 1 \in effects THEN cancelled ELSE cancelled \cup {1}
          /\ last' = "Cancel"
          /\ UNCHANGED <<log,directory,remaining,staged,epoch,effects,pending,buffered,allowed>>
Inspect == /\ Ready /\ 1 \in effects /\ allowed /\ buffered = "empty"
           /\ buffered' = "held" /\ last' = "Inspect"
           /\ UNCHANGED <<log,directory,remaining,staged,epoch,effects,pending,cancelled,allowed>>
Revoke == /\ allowed /\ allowed' = FALSE /\ last' = "Revoke"
          /\ UNCHANGED <<log,directory,remaining,staged,epoch,effects,pending,cancelled,buffered>>
Respond == /\ buffered = "held" /\ buffered' = "empty"
           /\ last' = IF CheckDisclosure /\ ~allowed THEN "Denied" ELSE "Respond"
           /\ UNCHANGED <<log,directory,remaining,staged,epoch,effects,pending,cancelled,allowed>>
Worker(i) == (Commit(i) \/ Settle(i)) /\ UNCHANGED claim
Repair == (\E o \in Owners : Rebuild(o)) /\ UNCHANGED claim
Route == (\E i \in Callers : SelectTable(i) \/ Admit(i) \/ Worker(i)
                         \/ ((Stage(i) \/ Duplicate(i)) /\ UNCHANGED claim))
         \/ Replace \/ Repair
         \/ (Scenario = "policy" /\ (Cancel \/ Inspect \/ Revoke \/ Respond) /\ UNCHANGED claim)
\* One independent later insert. A retry observes the frozen one-row
\* outcome even if the current Table now has two rows.
Observation ==
    /\ Scenario = "same" /\ Ready /\ 1 \in effects
    /\ CASE ~probe.lost -> /\ probe' = [probe EXCEPT !.lost = TRUE]
                            /\ last' = "LoseReply"
         [] probe.lost /\ probe.later = 0 -> /\ probe' = [probe EXCEPT !.later = 1]
                                              /\ last' = "LaterInsert"
         [] probe.later = 1 /\ probe.count = 0 ->
             /\ probe' = [probe EXCEPT !.count = IF CheckCounts THEN 1 ELSE 1 + probe.later]
             /\ last' = "Retry"
         [] OTHER -> FALSE
    /\ UNCHANGED <<log,claim,directory,remaining,staged,epoch,effects,pending,cancelled,buffered,allowed>>
Next == (Route /\ UNCHANGED probe) \/ Observation
Spec == Init /\ [][Next]_vars

\* Conditional recovery only. Once interruptions stop, a fair worker
\* scans the complete inventory, executes and settles existing work.
Advance == Repair \/ (\E i \in Callers : Worker(i) \/ (claim = i /\ Admit(i)))
FairSpec == Spec /\ WF_vars(Advance /\ UNCHANGED probe)
Recovered == (<>[](last # "Replace")) => <>[](Ready /\ claim = 0 /\ pending = {})

TruthfulCounts == probe.count \in 0..1
FingerprintConflict == \A i \in Callers : last = Tag("Duplicate",i) =>
    \E r \in Known(i) : Fingerprint(r.caller) = Fingerprint(i)
UniqueWinner == Cardinality({Key(i) : i \in Accepted}) = Len(log)
OriginalOnly == effects \subseteq Accepted
OrderedHistory == \A j,k \in DOMAIN log : j < k /\ Account(log[j].caller) = Account(log[k].caller)
                  => log[j].id < log[k].id
IndexComplete == Ready => directory = {log[j] : j \in DOMAIN log}
Fenced == last \in {"Admit1","Admit2","Admit3"} => log[Len(log)].generation = epoch
CurrentRights == last = "Respond" => allowed
StableOutcome == effects \cap cancelled = {}
Quota == \A i \in Callers : Cardinality({k \in Accepted : Account(k) = Account(i)}) <= Limit
Atomic == /\ pending \subseteq Accepted /\ cancelled \subseteq Accepted
          /\ \A i \in Accepted : IF Joined(i) THEN i \in effects \ pending
                                 ELSE i \in pending \cup effects \cup cancelled
=============================================================================
