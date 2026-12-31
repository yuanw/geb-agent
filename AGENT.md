# AGENT.md — Working Guide for `geb`

`geb` is a neuro-symbolic LLM agent architecture combining:
- **Typed Effect System** (Lean 4 verified kernel + Blood `needs`/`fails`/`provide` runtime)
- **Glean/Autolith-style Stacked Datalog Fact Store** (immutable facts, provenance, staleness & belief revision)
- **Closed-loop `with-transaction` Interactions** (Predict → Approve → Act → Observe → Reconcile/Undo)
- **LispM / Org-mode Human-in-the-Loop Control Plane** (planned in Slice 4)

See [PLAN.md](./PLAN.md) for the full project goal and vertical slice roadmap.

## Environment & Build Rules

1. **Always use Nix (`nix develop` or `direnv`).** Never install Lean 4 or Blood globally outside Nix.
   - Lean 4 toolchain (`lean`, `lake`) comes from `github:yuanw/lean-flakes` (`kernel/lean-toolchain`).
   - Blood toolchain (`blood`) comes from `github:grisetio/blood-nix`.
2. **Blood coding reference:** Read `$(nix build --no-link --print-out-paths .#blood-skill)/SKILL.md` (or `$BLOOD_NIX_SKILL/SKILL.md` inside `nix develop .#blood`) before writing non-trivial Blood code.
3. **Track new files in Git before Nix commands:** Nix flakes ignore untracked files (`git add` first).
4. **Verification before committing:**
   - Lean 4 kernel: `cd kernel && lake build` (and run kernel tests)
   - Blood runtime: `cd runtime && blood check && blood test`
   - Full Nix check: `nix build --no-link .#default .#runtime`

## Repo Layout

- `kernel/` — **Lean 4** verified core: Action DSL AST, effect-row & affine-witness typechecker, stratified Datalog store, and stdio RPC CLI (`geb-kernel`).
- `runtime/` — **Blood** effectful runtime: real-world handlers (`Fs`, `Http`, `Process`, `Clock`), `with_transaction` executor with rollback stack, and dry-run testing via `provide`.
- `emacs/` — *(Slice 4)* Thin `lispm-agent`-style Org-mode control plane.

## Architectural Invariants

- **Lean 4 is the gatekeeper:** No mutating action runs in Blood unless it has been checked by the Lean 4 kernel against `AllowedRow` and witness/linearity rules.
- **No blind edits / no unverified facts:** `proposeEdit` requires `Evidence p`; `applyEdit` consumes an affine `Approved plan` token; `assertFact` requires `Evidence`.
- **Append-only observations:** Rolling back a failed transaction reverts external state (`UndoHandle`), never `world/observation` or `plan/outcome` facts.
