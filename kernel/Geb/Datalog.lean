namespace Geb

inductive Layer where
  | codeIndex
  | projectKnowledge
  | sessionOverlay
  deriving Repr, BEq, DecidableEq

/-- Versioned Glean-inspired facts across `code.1`, `world.1`, `agent.1`, and `plan.1`. -/
inductive Fact where
  | codeFile (path sha256 lang : String)
  | codeCalls (caller callee : String)
  | worldFileEvidence (evId path sha256 : String)
  | worldObservation (obsId probe target status summary : String)
  | agentInvariant (id subject claim evId : String)
  | agentRetracted (targetId reason : String)
  | planExpectation (planId assumptionId probe target expected : String)
  | planOutcome (planId obsId status : String)
  deriving Repr, BEq

structure FactDelta where
  layer : Layer
  assertions : List Fact
  deriving Repr, BEq

/-- Three-layer stacked database (plus optional speculative overlays on top). -/
structure FactStore where
  codeIndex : List Fact := []
  projectKnowledge : List Fact := []
  overlays : List (List Fact) := [[]]
  deriving Repr

def FactStore.pushOverlay (db : FactStore) : FactStore :=
  { db with overlays := [] :: db.overlays }

def FactStore.popOverlay (db : FactStore) : FactStore :=
  match db.overlays with
  | [] => db
  | _ :: rest => { db with overlays := rest }

def FactStore.applyDelta (db : FactStore) (delta : FactDelta) : FactStore :=
  match delta.layer with
  | .codeIndex => { db with codeIndex := db.codeIndex ++ delta.assertions }
  | .projectKnowledge => { db with projectKnowledge := db.projectKnowledge ++ delta.assertions }
  | .sessionOverlay =>
      match db.overlays with
      | [] => { db with overlays := [delta.assertions] }
      | top :: rest => { db with overlays := (top ++ delta.assertions) :: rest }

def FactStore.allFacts (db : FactStore) : List Fact :=
  db.codeIndex ++ db.projectKnowledge ++ db.overlays.flatten

structure StaleInvariant where
  id : String
  subject : String
  claim : String
  path : String
  oldSha : String
  curSha : String
  deriving Repr, BEq

structure ActiveInvariant where
  id : String
  subject : String
  claim : String
  deriving Repr, BEq

structure DisputedAssumption where
  assumptionId : String
  planId : String
  expected : String
  actual : String
  deriving Repr, BEq

/-- Derived rule: `stale-invariant` when underlying file hash diverges from evidence hash. -/
def staleInvariants (db : FactStore) : List StaleInvariant :=
  let facts := db.allFacts
  facts.flatMap fun
    | .agentInvariant id sym claim evId =>
        facts.flatMap fun
          | .worldFileEvidence eId path oldSha =>
              if eId == evId then
                facts.filterMap fun
                  | .codeFile cPath curSha _ =>
                      if cPath == path && oldSha != curSha then
                        some { id, subject := sym, claim, path, oldSha, curSha }
                      else none
                  | _ => none
              else []
          | _ => []
    | _ => []

def isRetracted (facts : List Fact) (factId : String) : Bool :=
  facts.any fun
    | .agentRetracted tid _ => tid == factId
    | _ => false

/-- Derived rule: `active-invariant` = asserted ∧ ¬retracted ∧ ¬stale. -/
def activeInvariants (db : FactStore) : List ActiveInvariant :=
  let facts := db.allFacts
  let staleIds := (staleInvariants db).map (·.id)
  facts.filterMap fun
    | .agentInvariant id sym claim _ =>
        if !(isRetracted facts id) && !(staleIds.contains id) then
          some { id, subject := sym, claim }
        else none
    | _ => none

/-- Derived rule: `disputed-assumption` = expectation whose plan outcome was `:violated`. -/
def disputedAssumptions (db : FactStore) : List DisputedAssumption :=
  let facts := db.allFacts
  facts.flatMap fun
    | .planExpectation planId assumptionId probe target expected =>
        facts.flatMap fun
          | .planOutcome oPlanId obsId status =>
              if oPlanId == planId && status == "violated" then
                facts.filterMap fun
                  | .worldObservation wObsId wProbe wTarget _ summary =>
                      if wObsId == obsId && wProbe == probe && wTarget == target then
                        some { assumptionId, planId, expected, actual := summary }
                      else none
                  | _ => none
              else []
          | _ => []
    | _ => []

private def directCallers (facts : List Fact) (syms : List String) : List String :=
  facts.filterMap fun
    | .codeCalls caller callee =>
        if syms.contains callee && !(syms.contains caller) then some caller else none
    | _ => none

private def reachesFuel (facts : List Fact) (frontier : List String) : Nat → List String
  | 0 => frontier
  | n + 1 =>
      let next := directCallers facts frontier
      if next.isEmpty then frontier
      else reachesFuel facts (frontier ++ next) n

/-- Derived rule: transitive callers of `targetSym` (including `targetSym` itself). -/
def reachesCallers (db : FactStore) (targetSym : String) : List String :=
  let facts := db.allFacts
  reachesFuel facts [targetSym] (facts.length + 1)

/-- Derived rule: `context-relevant` active invariants for a symbol's transitive call graph. -/
def contextRelevant (db : FactStore) (targetSym : String) : List ActiveInvariant :=
  let neighborhood := reachesCallers db targetSym
  (activeInvariants db).filter fun inv => neighborhood.contains inv.subject

end Geb
