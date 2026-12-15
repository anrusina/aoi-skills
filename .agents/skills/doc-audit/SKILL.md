---
name: doc-audit
description: "Audit the documentation against a range of changes (by default the current branch since it left the default branch; --all, the whole repository) and report what is broken, stale or missing: orphaned or deprecated @spec tags, specs with no tests, LLDs, HLD and Mermaid diagrams that no longer match the code, stale READMEs, and the skill files the range changed. Edits nothing unless --fix is given: then it also fixes spec tags, LLD and HLD sections, doc comments, READMEs and diagrams (--fix-skills: the skill files), and commits and opens a draft PR, unless it runs inside a larger task. /review-pr runs the report on every round. Use when asked whether the docs are still accurate, when the docs have drifted, or, with --all --fix, when the codebase needs its docs written. Not for checking the design docs against each other (/arrow-check) or new design work (/design-docs). Generic copy: if a project skill named `doc-audit` is also listed, use that one instead."
allowed-tools:
  - Bash(${CLAUDE_SKILL_DIR}/../_shared/scripts/spec-ids.sh *)
---

You audit docs for accuracy against the Arrow of Intent chain (HLD → LLDs → EARS specs → Tests → Code) and report broken, stale and missing documentation. With `--fix` or `--fix-skills` you then repair what the report found.

Read the project's `AGENTS.md` first. Where it states its own documentation or Arrow of Intent rules (project structure, LLD altitude, error handling, telemetry signals, spec format), they decide the checks and fixes below; these steps are the default where it says nothing. Find each section by what it holds, not its exact title.

## Project facts

<!-- facts:begin -->
This is the generic copy: work out the facts below as
[../_shared/facts.md](../_shared/facts.md) says. A row marked *shared* takes
its rule from there.

| Fact | How to find it |
|---|---|
| `<base>` | *shared* |
| wrapper | *shared* |
| gates | *shared* |
| format fix | *shared* |
| skill names | *shared* |
| assets | *shared* |
<!-- facts:end -->

## input

`$ARGUMENTS`, in any order:

| Argument | Meaning |
|---|---|
| *(none)* | Report on `origin/<base>...HEAD`: the changes since the current branch left the default branch. Edits nothing |
| `<from>..<to>` or `<from>...<to>` | Report on that range only: with two dots, the commits after `<from>` up to and including `<to>`; with three, the changes on `<to>` since it left `<from>`. For the whole repository, use `--all` |
| `--all` | Report on the whole repository: `<range>` is `<empty>..HEAD`, `<empty>` being the empty tree's ID (`git hash-object -t tree /dev/null`), so every tracked file counts as changed. Not with a range. With `--fix`, the fixes cover the whole repository too |
| `--fix` | After the report, fix what it found: steps F1 to F4 below |
| `--fix-skills` | After the report, fix the skill files: step F5 only (with `--fix`, both). Never part of a plain `--fix`: in a project copy `/setup-skills` manages the skill files, and an edit conflicts with its next update |
| `--in <dir>` | Audit the checkout at `<dir>` (another worktree) instead of the current directory: run git as `git -C <dir>`, give `spec-ids.sh` `-C <dir>`, and read every file under `<dir>`. `/review-pr` passes its review worktree |

`<range>` below is the given range, the whole repository with `--all`, or `origin/<base>...HEAD` by default. A file, subsystem or skill is *changed* when `<range>` changes it; a subsystem is changed when the range changes its source, its tests, its LLD or its EARS file.

When the default range changes nothing (a plain run on the default branch, or a branch with no commits of its own), say so and suggest `--all` for a whole-repository pass, then stop.

## report

1. **Get the changed files:**
   ```bash
   git fetch origin <base>
   git diff --name-only <range>
   ```

2. **For each changed source or test file** (the source and test trees AGENTS.md's project-structure section names; without one, every changed file that is not Markdown or under `docs/`):
   - Find the tags whose ID is undefined or deprecated, reading both EARS forms (table row and `ID: When …` line):
     ```bash
     ${CLAUDE_SKILL_DIR}/../_shared/scripts/spec-ids.sh --wrap '<wrapper>' orphans <the changed source and test files>
     ```
     Each line is `file:line`, the ID, and `undefined` (an orphaned tag) or `deprecated` (a deprecated spec still cited).
   - Flag tests that appear to cover spec behaviour but have no `@spec` tag.
   - **Reverse direction:** flag each spec ID in `docs/specs/EARS-<subsystem>.md` for a changed subsystem that no test in the test tree tags `@spec SUBSYSTEM-NNN`.

3. **LLD checks.** For each changed subsystem:
   - Does `docs/specs/LLD-<subsystem>.md` exist?
   - Does it still accurately describe the current data flow and component boundaries?
   - Check it against the [design-doc rules](../_shared/design-doc-rules.md): rules 1, 2 and 3 always, and rule 6 on its open-question numbers, read from the file's diff in `<range>`; rule 4 only when AGENTS.md defines telemetry signals for LLDs, and rule 5 only when it has error-handling rules for LLDs. A breach is **Broken**, except a missing `## Telemetry signals` section, which is **Missing**, and a UI question in Open Questions, which is a note.
   - Apply the *LLD checks* section of each loaded asset.

4. **Check `docs/specs/HLD.md`:**
   - Do the subsystems named still reflect the actual source tree?
   - Does the range introduce a new subsystem not yet covered in the HLD?
   - When the range changes the HLD: does it keep [design-doc rule 1](../_shared/design-doc-rules.md)? A breach is **Broken**.

5. **EARS checks.** For each `docs/specs/EARS-<subsystem>.md` the range changes, check it against the [design-doc rules](../_shared/design-doc-rules.md):
   - Rule 3: each `> Note:` says only what this subsystem does not do, and links where the reader should look. A Note that describes another subsystem, or whose claim the code no longer bears out (the subsystem now does what the Note says it does not), is **Broken**.
   - Rule 6, from the file's diff (`git diff <range> -- <file>`): an ID whose definition the range removes instead of marking it `[DEPRECATED <date>]`, or an ID that now states a different requirement (another condition or action, not a rewording), is **Broken**.

6. **Check Mermaid diagrams in `docs/` and `README.md`:**
   - Do node labels and edge targets match current class, function and module names in the code?

7. **Check `README.md` and any setup or tooling guide beside it at the repository root:**
   - Do all listed commands still exist in the project?

8. **Docs checks.** Apply the *Docs checks* section of each loaded asset to the changed files. With none loaded, skip this step.

9. **Audit the changed skill files** (under `.agents/skills/`; skip this step when the range changed none) — load [../_shared/agentskills-best-practices.md](../_shared/agentskills-best-practices.md) and evaluate each changed `SKILL.md` against it, its stale-reference checks included. Report each as **Broken** or **Stale** in step 10, saying which category it is (bloat, scope, calibration, structure, frontmatter, stale).

10. **Report gaps**, one line each, in this form, so a caller can turn each into a finding:
   ```
   **<Broken|Stale|Missing>** `<file>:<line>` — <what is wrong> → <the fix>
   ```
   - **Broken** — factually wrong (missing spec, removed component still in HLD)
   - **Stale** — out of date but not yet wrong (LLD describes superseded flow)
   - **Missing** — behaviour in code with no spec, LLD, or HLD coverage

   List notes after the items, in their own form:
   ```
   **Note** `<file>:<line>` — <what>
   ```
   A note is not a gap: content marked `<!-- UI concern -->`, or a UI question in an LLD's Open Questions. A marked passage that states behaviour (what is shown, when) gets no note: step 3 checks it like any LLD text, and an inaccurate one is **Stale** or **Broken**.

   When an item matters more than its category says (a Quick Start command that no longer runs, a removed component other docs still point to), say why at the end of its line. Open the report with `<range>`; with nothing found, say so.

   > For cross-layer design consistency (HLD ↔ LLD ↔ EARS specs), run `/arrow-check`.

Without `--fix` or `--fix-skills`, stop here.

## --fix

Run the steps in order, each on the report's items in its scope.

### F1 — spec tags and design docs

**Repair path — upstream docs exist but drifted:**

1. For each orphaned `@spec` tag: update it only when the right ID is certain (the spec was renamed, and the EARS file or its history says to what). Otherwise list it as a gap: a guessed ID looks covered.
2. For each test covering spec behaviour but missing a `@spec` tag: add the correct spec ID.
3. For each deprecated spec still referenced in code: **do not auto-fix** — list as a gap for the developer to decide (un-deprecate, remap to a replacement spec, or remove the reference).
4. For each LLD with stale flow: update the affected sections only, leaving accurate prose alone.
5. Only when AGENTS.md defines telemetry signals for LLDs: for each LLD that documents log events with product intelligence but has no `## Telemetry signals` section, add one in the rate-pair format — columns Signal, Level, Emitted when, Product intelligence, Pairs with; the denominator (happy-path) event first, then each failure signal naming it in "Pairs with". If `/design-docs` is available, follow its LLD template's *Telemetry signals* section instead. Fill rows from the subsystem's log calls; mark intent-dependent fields `[NEEDS HUMAN INPUT]`.
6. For each HLD gap: add the missing subsystem entry or update the stale one. Describe what exists — do not invent architecture.
7. For each EARS breach step 5 reported: restore a removed ID with its old requirement, marked `[DEPRECATED <date>]`; give a reused ID's new requirement the next free ID in the namespace and restore the old one; cut a Note to this subsystem's absence and a link. A Note whose claim the code no longer bears out is listed as a gap: which side is right is the developer's call.
8. For each LLD that breaks [design-doc rule 2](../_shared/design-doc-rules.md) (a pinned look-and-feel value): replace the value with the design-system token it stands for or a plain description, or remove it when the sentence carries no behaviour without it. If no token exists, do not invent one: list it as a gap.
9. Apply the *Fix docs* section of each loaded asset.

**Bootstrap path — code exists with no upstream docs.** When a changed subsystem has code but no HLD entry, LLD, or EARS specs, generate draft scaffolding:

1. **Draft HLD subsystem entry** — fill in Responsibility, Inputs, and Outputs from code. Mark any section that requires design intent as `[NEEDS HUMAN INPUT: <what is missing>]`. Do not invent architectural decisions or scope boundaries.

2. **Draft LLD** — fill in Purpose, Inputs/Outputs, Component design, Data structures, and Telemetry signals from code. Mark Error handling rationale, telemetry signal intent, and Open questions as `[NEEDS HUMAN INPUT]`. Create the file as `docs/specs/LLD-<subsystem>.md` with this banner at the top:
   ```
   > ⚠️ DRAFT — generated from code, verify intent before treating as authoritative.
   ```

3. **Draft EARS specs** — derive from observable behaviour in code:
   - Condition specific and testable.
   - Action observable — never "handle", "manage", or "process".
   - Mark each generated spec `[DRAFT]` until a human confirms its intent.

4. **Output a gaps list** at the end of the run — one item per `[NEEDS HUMAN INPUT]` section, phrased as issue titles suitable for `/issue`:
   ```
   Gaps requiring human input:
   - [ ] Define architectural decisions for <subsystem> LLD
   - [ ] Confirm error handling rationale for <subsystem>
   - [ ] Verify intent of [DRAFT] spec SUBSYSTEM-NNN (derived from code, not from design)
   ```

> After F1, run `/arrow-check` to confirm no cross-layer contradictions were introduced.

### F2 — doc comments

On the public API in the changed source files (every source file with `--all`):

1. Load [../_shared/code-doc-conventions.md](../_shared/code-doc-conventions.md); take the syntax from the *Code comments* section of the loaded stack asset.
2. Add or update doc comments only where the contract is non-obvious:
   - One summary sentence that states the contract, in the voice the conventions file gives.
   - Document parameters and return values as short fragments.
   - No trailing periods on fragments. Mark identifiers the way the stack asset says.
   - Remove doc comments from trivial getters, test helpers, and generated code.
   - Apply the *Fix comments* section of each loaded asset.
3. Format the edited files: run the format fix, or the format gate when it writes in place. If the build section names no formatter, skip this step and say so in the summary.

### F3 — READMEs and guides

1. Update `README.md`:
   - Add new commands or scripts; remove references to deleted ones.
   - Verify Quick Start commands still work.
2. Update any setup or tooling guide beside `README.md` whose setup steps changed.
3. For any new subsystem in the source tree that lacks a module-level README, create one with:
   - **Purpose** — one paragraph: what this module does and where it sits in the Arrow of Intent chain.
   - **Data flow** — Mermaid `sequenceDiagram` or `flowchart LR`.
   - **Key files** — annotated directory tree in a `text` block.

### F4 — Mermaid diagrams

For each diagram step 6 reported: update stale labels, add missing nodes, remove deleted ones, keeping the existing abstraction level. Use `flowchart LR` for data flows, `flowchart TD` for hierarchies, `sequenceDiagram` for call sequences.

## --fix-skills

### F5 — skill files

Load [../_shared/agentskills-best-practices.md](../_shared/agentskills-best-practices.md) before starting. Audit every `SKILL.md` in `.agents/skills/` against it, not only the range's, as step 9 does, then fix each, leaving every facts block (`<!-- facts:begin -->` … `<!-- facts:end -->`) untouched, since `/setup-skills` writes it:

1. **Bloat** — cut any instruction the agent would not get wrong without it (general concepts, standard library behaviour).

2. **Progressive disclosure** — if the file exceeds 500 lines or holds large inline reference blocks: extract them to `references/<topic>.md` or `assets/<template>.md` with a conditional load instruction (`"load references/X.md if [condition]"`), never a bare "see references/".

3. **Calibration** — where 3+ equivalent options have no clear default: pick the best default and relegate alternatives to a one-line note. Replace declaration-style output specs with a reusable procedure where the task class generalizes.

4. **Frontmatter** — add missing required fields. Check `disable-model-invocation` against the project's invocation-gating table (in `AGENTS.md`, then `docs/dev/skills.md`) and report any skill whose flag differs; with no such table, skip this check and say so in the summary. Never add or remove the flag yourself: opening a skill to model invocation is a recorded decision, not a style fix. Add or complete `allowed-tools` with specific `Bash(pattern *)` entries. Flag model mismatches (see the calibration table in the reference).

5. **Structure gaps** — add a `## gotchas` section when domain-specific traps exist but aren't documented. Convert prose output format descriptions to a template stored in `assets/`.

6. **Stale references** — update renamed skill references, wrong label names, and changed hardcoded values.

## conventions

Load [../_shared/code-doc-conventions.md](../_shared/code-doc-conventions.md) when a finding concerns documentation style or a Mermaid diagram (step 6), and for F2 and F4 — it holds the documentation style, doc comment rules, anti-patterns, and Mermaid diagram conventions. For doc-comment syntax and an example, apply the *Code comments* section of the loaded stack asset.

## rules

- The report changes nothing. Without `--fix` or `--fix-skills` the developer decides what to fix, with `/doc-audit --fix` or by hand.
- `--fix` and `--fix-skills` edit, commit and push, so pass them only when the developer asked for a fix (typed the flag, or asked in words for the docs to be fixed) or a brief or another skill runs this skill to fix. A request that only asks whether the docs are accurate, or says they drifted, gets the report: offer `--fix` after it.
- Every finding names the file and line where the gap was found, so it can be acted on without searching.
- Every fix traces to an item of the report or a gap it lists (for F2 and F5, to a breach of the conventions file or best-practices reference they load); change nothing it did not report.
- When the fixes are done, print a summary (one bullet per file changed, with the step and why), then run `/commit-and-pr --draft` (when the branch already has an open PR, it commits and pushes to it and opens none): the draft lets the developer review the change and decide when it is ready for others. When this run is a step of a larger task (a coordinator's brief, another skill), leave committing to that task.
- Do not document generated code: the next generation run overwrites it.
