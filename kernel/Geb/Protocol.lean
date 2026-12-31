import Lean.Data.Json
import Geb.Effect
import Geb.Check
import Geb.Datalog

namespace Geb

open Lean

private def parseEffect (s : String) : Except String Effect :=
  match s with
  | "ReadFS" => .ok .ReadFS
  | "WriteFS" => .ok .WriteFS
  | "FactRead" => .ok .FactRead
  | "FactWrite" => .ok .FactWrite
  | "Approval" => .ok .Approval
  | "Observe" => .ok .Observe
  | "McpRead" => .ok .McpRead
  | "McpWrite" => .ok .McpWrite
  | "UntrustedExec" => .ok .UntrustedExec
  | other => .error s!"Unknown effect: {other}"

private def parseLayer (s : String) : Except String Layer :=
  match s with
  | "codeIndex" => .ok .codeIndex
  | "codeOverlay" => .ok .codeOverlay
  | "projectKnowledge" => .ok .projectKnowledge
  | "worktreeOverlay" => .ok .worktreeOverlay
  | "sessionOverlay" => .ok .sessionOverlay
  | other => .error s!"Unknown layer: {other}"

private def getStrField (j : Json) (k : String) : Except String String :=
  j.getObjValAs? String k

private def getStrListField (j : Json) (k : String) : Except String (List String) := do
  let arr ← j.getObjValAs? (Array String) k
  return arr.toList

partial def parseStep (j : Json) : Except String Step := do
  let kind ← getStrField j "kind"
  match kind with
  | "read_file" =>
      return .readFile (← getStrField j "out_ev") (← getStrField j "path")
  | "propose_edit" =>
      return .proposeEdit
        (← getStrField j "out_plan")
        (← getStrField j "path")
        (← getStrField j "old_text")
        (← getStrField j "new_text")
        (← getStrField j "ev_var")
  | "request_approval" =>
      return .requestApproval (← getStrField j "out_tok") (← getStrField j "plan_var")
  | "apply_edit" =>
      return .applyEdit
        (← getStrField j "out_ev")
        (← getStrField j "plan_var")
        (← getStrField j "tok_var")
  | "propose_command" =>
      return .proposeCommand
        (← getStrField j "out_plan")
        (← getStrField j "program")
        (← getStrListField j "args")
  | "run_command" =>
      return .runCommand
        (← getStrField j "out_ev")
        (← getStrField j "plan_var")
        (← getStrField j "tok_var")
  | "query_facts" =>
      return .queryFacts (← getStrField j "out_var") (← getStrField j "predicate")
  | "assert_invariant" =>
      return .assertInvariant
        (← getStrField j "out_id")
        (← getStrField j "subject")
        (← getStrField j "claim")
        (← getStrField j "ev_var")
  | "retract_fact" =>
      return .retractFact (← getStrField j "fact_id") (← getStrField j "reason")
  | "observe_probe" =>
      return .observeProbe
        (← getStrField j "out_obs")
        (← getStrField j "probe")
        (← getStrField j "target")
  | "mcp_observe" =>
      return .mcpObserve
        (← getStrField j "out_obs")
        (← getStrField j "server")
        (← getStrField j "tool")
        (← getStrField j "args_json")
  | "propose_mcp_call" =>
      return .proposeMcpCall
        (← getStrField j "out_plan")
        (← getStrField j "server")
        (← getStrField j "tool")
        (← getStrField j "args_json")
  | "mcp_call" =>
      return .mcpCall
        (← getStrField j "out_res")
        (← getStrField j "plan_var")
        (← getStrField j "tok_var")
  | "with_transaction" =>
      let intent ← getStrField j "intent"
      let assumptions ← getStrListField j "assumptions"
      let actArr ← j.getObjValAs? (Array Json) "act"
      let obsArr ← j.getObjValAs? (Array Json) "observe"
      let actSteps ← actArr.toList.mapM parseStep
      let obsSteps ← obsArr.toList.mapM parseStep
      let expectSummary ← getStrField j "expect"
      return .withTransaction intent assumptions actSteps obsSteps expectSummary
  | other => .error s!"Unknown step kind: {other}"

def parseFact (j : Json) : Except String Fact := do
  let kind ← getStrField j "kind"
  match kind with
  | "code/file" =>
      return .codeFile (← getStrField j "path") (← getStrField j "sha256") (← getStrField j "lang")
  | "code/calls" =>
      return .codeCalls (← getStrField j "caller") (← getStrField j "callee")
  | "world/file-evidence" =>
      return .worldFileEvidence (← getStrField j "ev_id") (← getStrField j "path") (← getStrField j "sha256")
  | "world/observation" =>
      return .worldObservation
        (← getStrField j "obs_id")
        (← getStrField j "probe")
        (← getStrField j "target")
        (← getStrField j "status")
        (← getStrField j "summary")
  | "agent/invariant" =>
      return .agentInvariant
        (← getStrField j "id")
        (← getStrField j "subject")
        (← getStrField j "claim")
        (← getStrField j "ev_id")
  | "agent/retracted" =>
      return .agentRetracted (← getStrField j "target_id") (← getStrField j "reason")
  | "plan/expectation" =>
      return .planExpectation
        (← getStrField j "plan_id")
        (← getStrField j "assumption_id")
        (← getStrField j "probe")
        (← getStrField j "target")
        (← getStrField j "expected")
  | "plan/outcome" =>
      return .planOutcome
        (← getStrField j "plan_id")
        (← getStrField j "obs_id")
        (← getStrField j "status")
  | other => .error s!"Unknown fact kind: {other}"

private def typeErrorToJson (e : TypeError) : Json :=
  Json.mkObj [
    ("phase", Json.str e.phase),
    ("location", Json.str e.location),
    ("message", Json.str e.message),
    ("hint", Json.str e.hint)
  ]

private def errJson (msg : String) : Json :=
  Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]

def handleRpcJson (db : FactStore) (req : Json) : FactStore × Json :=
  match getStrField req "op" with
  | .error e => (db, errJson e)
  | .ok "ping" =>
      (db, Json.mkObj [("ok", Json.bool true), ("version", Json.str version)])
  | .ok "push_overlay" =>
      (db.pushOverlay, Json.mkObj [("ok", Json.bool true)])
  | .ok "pop_overlay" =>
      (db.popOverlay, Json.mkObj [("ok", Json.bool true)])
  | .ok "check_plan" =>
      let res : Except String Json := do
        let allowedStrs ← getStrListField req "allowed"
        let allowed ← allowedStrs.mapM parseEffect
        let stepJsons ← req.getObjValAs? (Array Json) "steps"
        let steps ← stepJsons.toList.mapM parseStep
        match checkPlan allowed steps with
        | .ok checked =>
            return Json.mkObj [
              ("ok", Json.bool true),
              ("inferred_effects", Json.arr (checked.inferredEffects.map (fun e => Json.str e.toString)).toArray)
            ]
        | .error te =>
            return Json.mkObj [
              ("ok", Json.bool false),
              ("error", typeErrorToJson te)
            ]
      match res with
      | .ok out => (db, out)
      | .error e => (db, errJson e)
  | .ok "apply_delta" =>
      let res : Except String (FactStore × Json) := do
        let layer ← parseLayer (← getStrField req "layer")
        let factJsons ← req.getObjValAs? (Array Json) "assertions"
        let facts ← factJsons.toList.mapM parseFact
        let db' := db.applyDelta { layer, assertions := facts }
        return (db', Json.mkObj [
          ("ok", Json.bool true),
          ("total_facts", Json.num db'.allFacts.length)
        ])
      match res with
      | .ok pair => pair
      | .error e => (db, errJson e)
  | .ok "query" =>
      match getStrField req "name" with
      | .error e => (db, errJson e)
      | .ok "stale_invariants" =>
          let rows := (staleInvariants db).map fun r =>
            Json.mkObj [
              ("id", Json.str r.id),
              ("subject", Json.str r.subject),
              ("claim", Json.str r.claim),
              ("path", Json.str r.path),
              ("old_sha", Json.str r.oldSha),
              ("cur_sha", Json.str r.curSha)
            ]
          (db, Json.mkObj [("ok", Json.bool true), ("results", Json.arr rows.toArray)])
      | .ok "active_invariants" =>
          let rows := (activeInvariants db).map fun r =>
            Json.mkObj [
              ("id", Json.str r.id),
              ("subject", Json.str r.subject),
              ("claim", Json.str r.claim)
            ]
          (db, Json.mkObj [("ok", Json.bool true), ("results", Json.arr rows.toArray)])
      | .ok "disputed_assumptions" =>
          let rows := (disputedAssumptions db).map fun r =>
            Json.mkObj [
              ("assumption_id", Json.str r.assumptionId),
              ("plan_id", Json.str r.planId),
              ("expected", Json.str r.expected),
              ("actual", Json.str r.actual)
            ]
          (db, Json.mkObj [("ok", Json.bool true), ("results", Json.arr rows.toArray)])
      | .ok "context_relevant" =>
          match getStrField req "target" with
          | .error e => (db, errJson e)
          | .ok target =>
              let rows := (contextRelevant db target).map fun r =>
                Json.mkObj [
                  ("id", Json.str r.id),
                  ("subject", Json.str r.subject),
                  ("claim", Json.str r.claim)
                ]
              (db, Json.mkObj [("ok", Json.bool true), ("results", Json.arr rows.toArray)])
      | .ok other => (db, errJson s!"Unknown query name: {other}")
  | .ok other => (db, errJson s!"Unknown op: {other}")

def handleRpcLine (db : FactStore) (line : String) : FactStore × String :=
  match Json.parse line with
  | .error e => (db, (errJson s!"JSON parse error: {e}").compress)
  | .ok j =>
      let (db', out) := handleRpcJson db j
      (db', out.compress)

end Geb
