namespace Geb

inductive Effect where
  | ReadFS
  | WriteFS
  | FactRead
  | FactWrite
  | Approval
  | Observe
  | UntrustedExec
  deriving Repr, DecidableEq

def Effect.toString : Effect → String
  | .ReadFS => "ReadFS"
  | .WriteFS => "WriteFS"
  | .FactRead => "FactRead"
  | .FactWrite => "FactWrite"
  | .Approval => "Approval"
  | .Observe => "Observe"
  | .UntrustedExec => "UntrustedExec"

instance : ToString Effect := ⟨Effect.toString⟩

abbrev Row := List Effect
abbrev VarName := String

inductive Step where
  | readFile (outEv : VarName) (path : String)
  | proposeEdit (outPlan : VarName) (path oldText newText : String) (evVar : VarName)
  | requestApproval (outTok : VarName) (planVar : VarName)
  | applyEdit (outEv : VarName) (planVar tokVar : VarName)
  | queryFacts (outVar : VarName) (predicate : String)
  | assertInvariant (outId : VarName) (subject claim : String) (evVar : VarName)
  | retractFact (factId reason : String)
  | observeProbe (outObs : VarName) (probe target : String)
  | withTransaction
      (intent : String)
      (assumptions : List String)
      (act : List Step)
      (observe : List Step)
      (expectSummary : String)
  deriving Repr, BEq

structure TypeError where
  phase : String
  location : String
  message : String
  hint : String
  deriving Repr, BEq

structure CheckedPlan where
  steps : List Step
  inferredEffects : Row
  deriving Repr, BEq

def version : String := "0.1.0"

end Geb
