# `geb` — Project Goal & Vertical Slice Plan

## Project Goal

Most LLM agent harnesses are untyped imperative environments where a model emits loosely structured commands that mutate shared resources (files, processes, memory) with correctness enforced only by prompt conventions.

`geb` explores a **typed, closed-loop, neuro-symbolic agent architecture** inspired by:
- **Autolith** (`lambda-symbolics/autolith`): live symbolic runtime, evidence-backed facts & rules, active/passive `knowledge-mode`.
- **Glean** (`facebookincubator/Glean`): versioned typed predicate schemas, immutable content-addressed facts, stacked DBs, derived Datalog predicates.
- **LispM Agent** (`LispMachineLab/lispm-agent`): Emacs + Org-mode as the live inspectable context window, `TODO`/`WAITING` approval gates, Git-backed persistence.
- **agent-cat** (`jwiegley/agent-cat`): typed, compositional agent semantics with formal invariants.

### Core Architecture Split
- **Lean 4 (`kernel/`):** Pure, verified core — Action DSL AST, effect-row + affine-witness typechecker, versioned Datalog schema & stratified evaluator with Glean-style stacked overlays and file-level shadowing, and machine-checked safety theorems.
- **Blood (`runtime/`):** Fast native effectful runtime — real-world handlers with `needs { ... }`, `fails { ... }`, and `provide { ... }` for dry-run/sandboxed execution, XDG + `git worktree` stacked storage, structured concurrency for observation probes, and `with-transaction` rollback orchestration.
- **Emacs / Org-mode (`emacs/`):** Human-in-the-loop control plane for inspecting plans, editing expectations, and approving `WAITING` transactions.

### Universal Effect Lattice & Beyond-Coding Domains
While Slices 1–4 focus on code and infrastructure, the `geb` Strange Loop generalizes to **any domain with real-world facts, constraints, and irreversible actions** (e.g., NixOS host deploys in `nix-home` with zero git changes, PC hardware builds, or vacation planning):
- **`Observe`** — read-only inspection (files, web/MCP, SSH, HTTP probes); mints hash- or timestamp-backed `Evidence`.
- **`FactRead` / `FactWrite`** — query and revise beliefs in Datalog (hash-based staleness for code; TTL-based staleness for prices, stock, and host state).
- **`Approval`** — human Org-mode `WAITING` gate minting an affine `Approved` token.
- **`ReversibleAct`** — must produce a linear `UndoHandle` (file backup, NixOS generation rollback, or compensating cancel API).
- **`IrreversibleAct`** — explicitly marked (spending money, non-refundable bookings, destructive ops); always requires explicit human `Approval`.
- **Named Spaces:** Non-git tasks store facts under `$XDG_DATA_HOME/geb/spaces/<name>/facts.jsonl` alongside an Org-mode document.

### Key Requirement: Glean-Style `git worktree` Stacked Databases
Parallel agents and branches operate in separate `git worktree`s without duplicating indexes or corrupting each other's beliefs:
- **Shared Base Code Index (Layer 1a):** Immutable `commits/<head-sha>/code-index.jsonl` under `$XDG_CACHE_HOME/geb/repos/<repo-slug>/` (keyed by `git rev-parse --git-common-dir`), reused across every worktree on the same `HEAD`.
- **Incremental Dirty Overlay (Layer 1b):** `worktrees/<wt-slug>/dirty-index.jsonl` indexes only dirty/untracked files (`git status --porcelain`) and **shadows** Layer 1a `code/file` facts by `path` in Lean 4's `FactStore`.
- **Shared Project Knowledge (Layer 2a):** `repos/<repo-slug>/facts.jsonl` under `$XDG_DATA_HOME/geb/` holds promoted invariants and decisions shared by all worktrees.
- **Worktree Knowledge Overlay (Layer 2b):** `repos/<repo-slug>/worktrees/<wt-slug>/overlay.jsonl` isolates worktree-local hypotheses, `world/observation`, and `plan/outcome` facts until promoted or garbage-collected.

---

## Vertical Slices

### Slice 1 — Verified Effect Checker + Datalog Core + Transaction Loop *(Current)*
**Goal:** End-to-end typed plan validation, Datalog staleness/belief-revision rules, and a working `with-transaction` executor with dry-run (`MemFs`) and rollback.
- **Lean 4 (`kernel/`):**
  - `Geb/Effect.lean`: `Effect` rows, `TypeError`, witness types (`Evidence`, `EditPlan`, `Approved`), and `Plan` AST (`readFile`, `proposeEdit`, `requestApproval`, `applyEdit`, `query`, `assertFact`, `retractFact`, `withTransaction`).
  - `Geb/Check.lean`: Static checker enforcing `InferredRow ⊆ AllowedRow`, unforgeable `Evidence`, singleton `Approved plan` matching, and affine single-use consumption of `Approved`, plus initial Lean 4 theorems.
  - `Geb/Datalog.lean`: 3-layer stacked fact store (`CodeIndex`, `ProjectKnowledge`, `SessionOverlay`), versioned predicates (`code/file`, `world/file-evidence`, `world/observation`, `agent/invariant`, `agent/retracted`, `plan/expectation`, `plan/outcome`), and derived queries (`stale-invariant`, `active-invariant`, `disputed-assumption`).
  - `Main.lean`: CLI / JSON-lines interface for checking plans and evaluating Datalog queries.
- **Blood (`runtime/`):**
  - Typed `Observation`, `UndoHandle`, `Expectation`, and `with_transaction` executor using `needs { std.sys.Fs }` and `fails { ... }`.
  - Automated rollback on expectation mismatch while preserving `world/observation` + `plan/outcome` facts.
  - Unit tests using `provide { std.sys.MemFs }` covering both `:confirmed` and `:violated` → `:rolled-back` flows.

### Slice 2 — Live Lean 4 ↔ Blood IPC Bridge + Git-Backed Fact Log
**Goal:** Connect `geb-runtime` (Blood) to `geb-kernel` (Lean 4) over stdio JSON-RPC, and persist Layer 2 facts to `.agent/facts/*.jsonl` in Git.
- Persistent Lean 4 kernel subprocess spawned by Blood.
- `check_plan` → execute → `apply_delta` → `query_facts` round-trip.
- Real filesystem + HTTP probe (`std.net.Http`) transaction test (e.g., edit file, probe endpoint/command, rollback on failure, query `disputed-assumption`).

### Slice 3 — Codebase Indexer (Layer 1) + LLM Planner Loop
**Goal:** Populate Layer 1 (`code/file`, `code/symbol`, `code/calls`) and wire an LLM client in Blood that emits typed Action DSL plans and self-repairs from Lean 4 `TypeError` diagnostics.
- File-hash & symbol indexer populating Layer 1.
- `context-relevant` Datalog projection for `active` vs. `passive` `knowledge-mode`.
- LLM plan generation → Lean 4 typecheck → self-repair loop on type error.

### Slice 4 — Typed Skills & Fail-Closed MCP Integration *(Current)*
**Goal:** Integrate Skills (`SKILL.md` + optional typed manifest) and MCP servers into `geb`'s static effect system and Datalog Strange Loop without introducing untyped `IO` escape hatches.
- **Lean 4 (`kernel/`):**
  - `McpRead` and `McpWrite` effects in `Geb/Effect.lean`, `Geb/Check.lean`, and `Geb/Protocol.lean`.
  - `mcpObserve` (allowed in `with_transaction.observe`, mints `Evidence`) and `proposeMcpCall` → `requestApproval` → `mcpCall` (requires `McpWrite` + affine `Approved` token).
- **Blood (`runtime/`):**
  - `skills.blood`: discovers `SKILL.md` + optional `skill.json` from `$XDG_CONFIG_HOME/geb/skills/` and external dirs (e.g. `$BLOOD_NIX_SKILL`), enforces `skill.allowed_effects ⊆ agent.allowed_row`, and indexes `skill/available` facts.
  - `mcp.blood`: fail-closed MCP tool classifier (`readOnlyHint: true` → `McpRead`; `destructiveHint: true` or unannotated → `Irreversible`/`Approval`), stdio JSON-RPC client (`initialize`, `tools/list`, `tools/call`), and `world/observation` recording with hermetic tests.

### Slice 5 — Emacs / Org-Mode Control Plane (`lispm-agent` Style)
**Goal:** Interactive human-in-the-loop workflow inside Emacs.
- Suspended `requestApproval` / `with-transaction` rendered as Org `TODO WAITING` blocks (showing Action, Observation Probe, Expected Outcome, Undo Policy).
- Editing expectations or approving/rejecting resumes the Blood runtime continuation.
- Live Org knowledge view for `active-invariant`, `stale-invariant`, and `disputed-assumption`.
