----------------------- MODULE WriteTokenRouting -----------------------
EXTENDS Naturals, FiniteSets
\* Two distinct canonical writes reuse one account/token. Routes 1 and 2
\* stand for separate Table partitions, route 3 for the Catalog DDL owner.
CONSTANTS SecondRoute, Serialize, RequireCoverage, FenceCommit
Callers == 1..2
Routes == 1..3
Route(i) == IF i = 1 THEN 1 ELSE SecondRoute
VARIABLES writes, indexed, reserved, ticket, epoch, ready, scanned, stale, last
vars == <<writes, indexed, reserved, ticket, epoch, ready, scanned, stale, last>>
Init == /\ writes = [i \in Callers |-> 0] /\ indexed = 0 /\ reserved = 0
        /\ ticket = [i \in Callers |-> 0] /\ epoch = 1 /\ ready = TRUE
        /\ scanned = Routes /\ stale = FALSE /\ last = "Init"
\* An accepted hit uses its original. Neither a retry nor a conflicting SQL
\* fingerprint prepares another write when the account key is already indexed.
Prepare(i) == /\ ready /\ indexed = 0 /\ (~Serialize \/ reserved = 0)
              /\ ticket[i] # epoch /\ reserved # i
              /\ ticket' = [ticket EXCEPT ![i] = epoch] /\ reserved' = i
              /\ UNCHANGED <<writes, indexed, epoch, ready, scanned, stale>>
              /\ last' = IF i = 1 THEN "Prepare1" ELSE "Prepare2"
\* One authoritative frame at Route(i) records the original and outcome.
\* A process may lose its response or die before publishing the index.
Commit(i) == /\ ticket[i] # 0 /\ (~FenceCommit \/ ticket[i] = epoch)
             /\ writes[i] < 2
             /\ writes' = [writes EXCEPT ![i] = @ + 1]
             /\ stale' = (stale \/ ticket[i] # epoch)
             /\ ticket' = [ticket EXCEPT ![i] = 0]
             /\ UNCHANGED <<indexed, reserved, epoch, ready, scanned>>
             /\ last' = IF i = 1 THEN "Commit1" ELSE "Commit2"
Publish(i) == /\ ready /\ reserved = i /\ writes[i] > 0 /\ ticket[i] = 0
              /\ indexed' = i /\ reserved' = 0
              /\ UNCHANGED <<writes, ticket, epoch, ready, scanned, stale>>
              /\ last' = IF i = 1 THEN "Publish1" ELSE "Publish2"
\* A stale physical writer can still attempt to use its old ticket. The WAL
\* owner checks the epoch at commit. Reopening forgets reservations and index.
Crash == /\ epoch = 1 /\ epoch' = 2 /\ ready' = FALSE /\ scanned' = {}
         /\ indexed' = 0 /\ reserved' = 0
         /\ UNCHANGED <<writes, ticket, stale>> /\ last' = "Crash"
Recover(r) ==
    LET found == {i \in Callers : Route(i) = r /\ writes[i] > 0}
    IN /\ ~ready /\ r \notin scanned
       /\ scanned' = scanned \cup {r}
       /\ indexed' = IF found = {} THEN indexed ELSE CHOOSE i \in found : TRUE
       /\ UNCHANGED <<writes, reserved, ticket, epoch, ready, stale>>
       /\ last' = "RecoverRoute"
Serve == /\ ~ready /\ (~RequireCoverage \/ scanned = Routes) /\ ready' = TRUE
         /\ UNCHANGED <<writes, indexed, reserved, ticket, epoch, scanned, stale>>
         /\ last' = "Serve"
Next == (\E i \in Callers : Prepare(i) \/ Commit(i) \/ Publish(i))
        \/ Crash \/ (\E r \in Routes : Recover(r)) \/ Serve
Spec == Init /\ [][Next]_vars
TypeOK == /\ SecondRoute \in Routes /\ writes \in [Callers -> 0..2]
          /\ indexed \in 0..2 /\ reserved \in 0..2 /\ ticket \in [Callers -> 0..2]
          /\ scanned \subseteq Routes /\ epoch \in 1..2
FencedCommit == ~stale
AccountTokenUnique == writes[1] + writes[2] <= 1
RecoverableLookup == ready /\ reserved = 0 =>
    (IF indexed = 0 THEN writes[1] + writes[2] = 0 ELSE writes[indexed] = 1)
=============================================================================
