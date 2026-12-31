import Geb.Effect

namespace Geb

structure CheckState where
  evVars : List (VarName × String) := []
  planVars : List (VarName × String) := []
  /-- `(tokVar, planVar, consumed)` for affine single-use `Approved plan` tokens. -/
  tokVars : List (VarName × VarName × Bool) := []
  usedEffects : Row := []
  deriving Repr

def addEffect (eff : Effect) (s : CheckState) : CheckState :=
  if s.usedEffects.contains eff then s else { s with usedEffects := s.usedEffects ++ [eff] }

def checkEffect (allowed : Row) (loc : String) (eff : Effect) : Except TypeError Unit :=
  if allowed.contains eff then
    .ok ()
  else
    .error {
      phase := "effect_row"
      location := loc
      message := s!"Effect `{eff}` is not permitted in this agent's effect row."
      hint := s!"Allowed effects: {allowed.map Effect.toString}"
    }

theorem checkEffect_mem {allowed : Row} {loc : String} {eff : Effect}
    (h : checkEffect allowed loc eff = .ok ()) : eff ∈ allowed := by
  unfold checkEffect at h
  split at h
  · exact List.contains_iff_mem.mp ‹_›
  · cases h

def consumeTok (tokVar planVar loc : String)
    (toks : List (VarName × VarName × Bool))
    : Except TypeError (List (VarName × VarName × Bool)) :=
  match toks with
  | [] =>
      .error {
        phase := "witness_mismatch"
        location := loc
        message := s!"Unknown approval token `{tokVar}`."
        hint := s!"Call `requestApproval` on `{planVar}` first to mint an approval token."
      }
  | (t, p, used) :: rest =>
      if t == tokVar then
        if used then
          .error {
            phase := "linearity"
            location := loc
            message := s!"Approval token `{tokVar}` has already been consumed."
            hint := "Approval tokens are single-use (affine); request a fresh approval for another edit."
          }
        else if p != planVar then
          .error {
            phase := "witness_mismatch"
            location := loc
            message := s!"Expected `Approved {planVar}`, got `Approved {p}`."
            hint := s!"Call `requestApproval` on `{planVar}` to obtain a matching token."
          }
        else
          .ok ((t, p, true) :: rest)
      else
        match consumeTok tokVar planVar loc rest with
        | .ok rest' => .ok ((t, p, used) :: rest')
        | .error e => .error e

theorem consumeTok_prevents_reuse_head {t p loc : String} {rest : List (VarName × VarName × Bool)} :
    ∃ err, consumeTok t p loc ((t, p, true) :: rest) = .error err := by
  unfold consumeTok
  simp

private def lookupVar (name : VarName) (env : List (VarName × String)) : Option String :=
  match env with
  | [] => none
  | (k, v) :: rest => if k == name then some v else lookupVar name rest

mutual
  def checkStep (allowed : Row) (idx : Nat) (step : Step) (st : CheckState)
      : Except TypeError CheckState :=
    let loc := s!"step {idx}"
    match step with
    | .readFile outEv path => do
        checkEffect allowed loc .ReadFS
        let st := addEffect .ReadFS st
        return { st with evVars := (outEv, path) :: st.evVars }

    | .proposeEdit outPlan path _ _ evVar => do
        match lookupVar evVar st.evVars with
        | none =>
            throw {
              phase := "witness_mismatch"
              location := loc
              message := s!"Unknown evidence handle `{evVar}` in `proposeEdit`."
              hint := s!"Read `{path}` first with `readFile` to obtain `Evidence {path}`."
            }
        | some evPath =>
            if evPath != path then
              throw {
                phase := "witness_mismatch"
                location := loc
                message := s!"Evidence `{evVar}` is for `{evPath}`, not `{path}`."
                hint := s!"Call `readFile` on `{path}` before proposing an edit to it."
              }
            else
              return { st with planVars := (outPlan, path) :: st.planVars }

    | .requestApproval outTok planVar => do
        checkEffect allowed loc .Approval
        match lookupVar planVar st.planVars with
        | none =>
            throw {
              phase := "witness_mismatch"
              location := loc
              message := s!"Unknown edit plan `{planVar}` in `requestApproval`."
              hint := "Construct an edit plan via `proposeEdit` before requesting approval."
            }
        | some _ =>
            let st := addEffect .Approval st
            return { st with tokVars := (outTok, planVar, false) :: st.tokVars }

    | .applyEdit outEv planVar tokVar => do
        checkEffect allowed loc .WriteFS
        checkEffect allowed loc .FactWrite
        match lookupVar planVar st.planVars with
        | none =>
            throw {
              phase := "witness_mismatch"
              location := loc
              message := s!"Unknown edit plan `{planVar}` in `applyEdit`."
              hint := "Construct an edit plan via `proposeEdit` first."
            }
        | some path =>
            let toks' ← consumeTok tokVar planVar loc st.tokVars
            let st := addEffect .WriteFS (addEffect .FactWrite st)
            return { st with tokVars := toks', evVars := (outEv, path) :: st.evVars }

    | .proposeCommand outPlan program _ => do
        return { st with planVars := (outPlan, s!"cmd:{program}") :: st.planVars }

    | .runCommand outEv planVar tokVar => do
        checkEffect allowed loc .WriteFS
        checkEffect allowed loc .FactWrite
        match lookupVar planVar st.planVars with
        | none =>
            throw {
              phase := "witness_mismatch"
              location := loc
              message := s!"Unknown command plan `{planVar}` in `runCommand`."
              hint := "Construct a command plan via `proposeCommand` before calling `runCommand`."
            }
        | some target =>
            let toks' ← consumeTok tokVar planVar loc st.tokVars
            let st := addEffect .WriteFS (addEffect .FactWrite st)
            return { st with tokVars := toks', evVars := (outEv, target) :: st.evVars }

    | .queryFacts _ _ => do
        checkEffect allowed loc .FactRead
        return addEffect .FactRead st

    | .assertInvariant _ _ _ evVar => do
        checkEffect allowed loc .FactWrite
        match lookupVar evVar st.evVars with
        | none =>
            throw {
              phase := "witness_mismatch"
              location := loc
              message := s!"Cannot assert fact without a valid `Evidence` handle (`{evVar}`)."
              hint := "Mint an `Evidence` token via `readFile` or `observeProbe` first."
            }
        | some _ =>
            return addEffect .FactWrite st

    | .retractFact _ _ => do
        checkEffect allowed loc .FactWrite
        return addEffect .FactWrite st

    | .observeProbe outObs _ target => do
        checkEffect allowed loc .Observe
        let st := addEffect .Observe st
        return { st with evVars := (outObs, target) :: st.evVars }

    | .mcpObserve outObs server tool _ => do
        checkEffect allowed loc .McpRead
        let st := addEffect .McpRead st
        return { st with evVars := (outObs, s!"mcp:{server}/{tool}") :: st.evVars }

    | .proposeMcpCall outPlan server tool _ => do
        return { st with planVars := (outPlan, s!"mcp:{server}/{tool}") :: st.planVars }

    | .mcpCall outRes planVar tokVar => do
        checkEffect allowed loc .McpWrite
        checkEffect allowed loc .FactWrite
        match lookupVar planVar st.planVars with
        | none =>
            throw {
              phase := "witness_mismatch"
              location := loc
              message := s!"Unknown MCP call plan `{planVar}` in `mcpCall`."
              hint := "Construct an MCP call plan via `proposeMcpCall` before calling `mcpCall`."
            }
        | some target =>
            let toks' ← consumeTok tokVar planVar loc st.tokVars
            let st := addEffect .McpWrite (addEffect .FactWrite st)
            return { st with tokVars := toks', evVars := (outRes, target) :: st.evVars }

    | .withTransaction _ _ actSteps obsSteps _ => do
        checkEffect allowed loc .FactWrite
        let st1 ← checkSteps allowed (idx + 1) actSteps (addEffect .FactWrite st)
        -- Observe block is statically restricted to read-only observation effects.
        let obsAllowed : Row := [.Observe, .FactRead, .McpRead]
        let st2 ← checkSteps obsAllowed (idx + 100) obsSteps st1
        return st2

  def checkSteps (allowed : Row) (startIdx : Nat) (steps : List Step) (st : CheckState)
      : Except TypeError CheckState :=
    match steps with
    | [] => .ok st
    | s :: rest => do
        let st' ← checkStep allowed startIdx s st
        checkSteps allowed (startIdx + 1) rest st'
end

def checkPlan (allowed : Row) (steps : List Step) : Except TypeError CheckedPlan := do
  let finalState ← checkSteps allowed 1 steps {}
  return { steps := steps, inferredEffects := finalState.usedEffects }

end Geb
