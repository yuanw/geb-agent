import Geb

open Geb

private def assertTrue (name : String) (cond : Bool) : IO Unit := do
  if !cond then
    throw (IO.userError s!"FAILED: {name}")
  IO.println s!"  ok: {name}"

private def runTests : IO Unit := do
  IO.println "Running geb-kernel self-tests..."

  let fullRow : Row := [.ReadFS, .WriteFS, .FactRead, .FactWrite, .Approval, .Observe]
  let readOnlyRow : Row := [.ReadFS, .FactRead]

  -- 1. Valid multi-step plan with transaction passes typechecker
  let validPlan : List Step := [
    .queryFacts "invs" "active-invariant",
    .readFile "ev1" "src/auth.lisp",
    .assertInvariant "inv1" "auth/refresh" "Hold *session-lock*" "ev1",
    .proposeEdit "plan1" "src/auth.lisp" "old" "new" "ev1",
    .requestApproval "tok1" "plan1",
    .withTransaction "Fix refresh lock" ["inv1"]
      [.applyEdit "ev2" "plan1" "tok1"]
      [.observeProbe "obs1" "http-get" "http://localhost:8080/health"]
      "status == 200"
  ]
  match checkPlan fullRow validPlan with
  | .ok checked =>
      assertTrue "valid plan typechecks" (checked.inferredEffects.contains .WriteFS)
  | .error e =>
      throw (IO.userError s!"Expected valid plan to pass, got: {repr e}")

  -- 2. Read-only subagent rejected when attempting WriteFS
  match checkPlan readOnlyRow validPlan with
  | .error e => assertTrue "read-only row blocks WriteFS/FactWrite" (e.phase == "effect_row")
  | .ok _ => throw (IO.userError "Expected read-only plan to fail")

  -- 3. Approval token replay rejected (affine linearity)
  let replayPlan : List Step := [
    .readFile "ev1" "src/auth.lisp",
    .proposeEdit "plan1" "src/auth.lisp" "a" "b" "ev1",
    .requestApproval "tok1" "plan1",
    .applyEdit "ev2" "plan1" "tok1",
    .applyEdit "ev3" "plan1" "tok1"
  ]
  match checkPlan fullRow replayPlan with
  | .error e => assertTrue "affine approval prevents replay" (e.phase == "linearity")
  | .ok _ => throw (IO.userError "Expected approval replay to fail")

  -- 4. Approval bait-and-switch rejected (singleton plan match)
  let swapPlan : List Step := [
    .readFile "ev1" "src/auth.lisp",
    .proposeEdit "plan1" "src/auth.lisp" "a" "b" "ev1",
    .proposeEdit "plan2" "src/auth.lisp" "a" "evil" "ev1",
    .requestApproval "tok1" "plan1",
    .applyEdit "ev2" "plan2" "tok1"
  ]
  match checkPlan fullRow swapPlan with
  | .error e => assertTrue "approval swap rejected" (e.phase == "witness_mismatch")
  | .ok _ => throw (IO.userError "Expected approval swap to fail")

  -- 5. Observe block inside withTransaction cannot mutate
  let impureObservePlan : List Step := [
    .readFile "ev1" "src/auth.lisp",
    .proposeEdit "plan1" "src/auth.lisp" "a" "b" "ev1",
    .requestApproval "tok1" "plan1",
    .withTransaction "Impure observe" []
      []
      [.applyEdit "ev2" "plan1" "tok1"]
      "none"
  ]
  match checkPlan fullRow impureObservePlan with
  | .error e => assertTrue "impure observe block rejected" (e.phase == "effect_row")
  | .ok _ => throw (IO.userError "Expected impure observe block to fail")

  -- 6. Stacked Datalog: stale-invariant, active-invariant, context-relevant, disputed-assumption
  let db0 : FactStore := {}
  let db1 := db0.applyDelta {
    layer := .codeIndex
    assertions := [
      .codeFile "src/auth.lisp" "sha-v1" "lisp",
      .codeFile "src/stale.lisp" "sha-v2" "lisp",
      .codeCalls "api/handler" "auth/refresh",
      .codeCalls "auth/refresh" "token-cache/put"
    ]
  }
  let db2 := db1.applyDelta {
    layer := .projectKnowledge
    assertions := [
      .worldFileEvidence "ev-auth" "src/auth.lisp" "sha-v1",
      .worldFileEvidence "ev-stale" "src/stale.lisp" "sha-v1",
      .agentInvariant "inv-auth" "api/handler" "Hold session lock" "ev-auth",
      .agentInvariant "inv-stale" "stale/fn" "Old assumption" "ev-stale",
      .planExpectation "plan-9" "inv-auth" "http-get" "/health" "status == 200",
      .worldObservation "obs-9" "http-get" "/health" "error" "status == 500",
      .planOutcome "plan-9" "obs-9" "violated"
    ]
  }
  assertTrue "staleInvariants detects changed file hash" ((staleInvariants db2).length == 1)
  assertTrue "activeInvariants excludes stale fact" ((activeInvariants db2).length == 1)
  assertTrue "contextRelevant walks transitive callers"
    ((contextRelevant db2 "token-cache/put").any (·.id == "inv-auth"))
  assertTrue "disputedAssumptions flags falsified invariant"
    ((disputedAssumptions db2).any (·.assumptionId == "inv-auth"))

  -- 6b. Worktree codeOverlay shadows base codeIndex by path without mutating Base DB
  let db3 := db2.applyDelta {
    layer := .codeOverlay
    assertions := [.codeFile "src/auth.lisp" "sha-dirty-wt2" "lisp"]
  }
  assertTrue "codeOverlay dirty edit marks base invariant stale in this worktree"
    ((staleInvariants db3).any (·.id == "inv-auth"))
  assertTrue "base db2 remains unaffected (isolated across worktrees)"
    ((activeInvariants db2).any (·.id == "inv-auth"))

  -- 7. JSON-lines RPC round-trip
  let (dbRpc1, respPing) := handleRpcLine {} "{\"op\":\"ping\"}"
  assertTrue "rpc ping returns ok" ((respPing.splitOn "\"ok\":true").length > 1)
  let (_, respCheck) := handleRpcLine dbRpc1
    "{\"op\":\"check_plan\",\"allowed\":[\"ReadFS\"],\"steps\":[{\"kind\":\"read_file\",\"out_ev\":\"ev1\",\"path\":\"a.lisp\"}]}"
  assertTrue "rpc check_plan returns ok" ((respCheck.splitOn "\"ok\":true").length > 1)

  -- 8. MCP typed effects: mcpObserve mints Evidence; mcpCall requires McpWrite + affine Approved
  let mcpRow : Row := [.McpRead, .McpWrite, .FactWrite, .Approval]
  let mcpPlan : List Step := [
    .mcpObserve "obs1" "github" "get_pr" "{}",
    .assertInvariant "inv-pr" "pr/123" "CI must be green" "obs1",
    .proposeMcpCall "mplan1" "github" "post_comment" "{\"body\":\"ok\"}",
    .requestApproval "mtok1" "mplan1",
    .mcpCall "mres1" "mplan1" "mtok1"
  ]
  match checkPlan mcpRow mcpPlan with
  | .ok checked =>
      assertTrue "valid MCP plan typechecks" (checked.inferredEffects.contains .McpWrite)
  | .error e =>
      throw (IO.userError s!"Expected valid MCP plan to pass, got: {repr e}")

  let mcpReadOnly : Row := [.McpRead, .FactWrite]
  match checkPlan mcpReadOnly mcpPlan with
  | .error e => assertTrue "McpRead-only row blocks McpWrite/Approval" (e.phase == "effect_row")
  | .ok _ => throw (IO.userError "Expected McpRead-only plan to fail")

  -- 9. Mutating command step requires Approval + WriteFS + FactWrite
  let cmdPlan : List Step := [
    .proposeCommand "cplan1" "nix" ["flake", "update"],
    .requestApproval "ctok1" "cplan1",
    .withTransaction "Update flake.lock" []
      [.runCommand "cev1" "cplan1" "ctok1"]
      [.observeProbe "cobs1" "command-exit-0" "nix"]
      "exit 0"
  ]
  match checkPlan fullRow cmdPlan with
  | .ok checked => assertTrue "mutating command plan typechecks" (checked.inferredEffects.contains .WriteFS)
  | .error e => throw (IO.userError s!"Expected command plan to pass, got: {repr e}")

  IO.println "All geb-kernel tests passed."

partial def runRpcLoop (db : FactStore) : IO Unit := do
  let stdin ← IO.getStdin
  let line ← stdin.getLine
  if line.isEmpty then
    return ()
  let trimmed := line.trimAscii.toString
  if trimmed.isEmpty then
    runRpcLoop db
  else
    let (db', resp) := handleRpcLine db trimmed
    IO.println resp
    (← IO.getStdout).flush
    runRpcLoop db'

def main (args : List String) : IO Unit := do
  match args with
  | ["--test"] => runTests
  | ["--rpc"] => runRpcLoop {}
  | _ => IO.println s!"geb-kernel {Geb.version} (use --test or --rpc)"
