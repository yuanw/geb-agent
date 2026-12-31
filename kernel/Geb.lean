namespace Geb

inductive Effect where
  | ReadFS
  | WriteFS
  | FactRead
  | FactWrite
  | Approval
  | Observe
  | UntrustedExec
  deriving Repr, BEq, DecidableEq

def version : String := "0.1.0"

end Geb
