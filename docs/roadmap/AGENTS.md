# Working on the roadmap

Follow the [documentation instructions](../AGENTS.md). This directory owns
milestone scope, dependencies, design, executable delivery items and acceptance.
Read the [index](README.md) and affected milestone before editing. Current usage
belongs to the handbook/contracts; executed results belong to
[qualification history](../history/qualification/README.md).

## Keep one current plan

Only `README.md`, `AGENTS.md` and numbered milestone Markdown files belong here.
Do not create supporting implementation, completion, next-slice or review files.
Integrate their decisions and executable work into the owning milestone. A
cross-milestone effort has one coordinating owner and explicit prerequisite
outcomes in the other owners; it does not get another worklist.

Keep README short and organized around **Delivery phases** and **Milestone
sequence**. Each table row states one outcome. Detailed design, checkpoints,
performance budgets, migration inventories and progress belong in milestones.
Do not append dated reviews or duplicate the sequence with a checkpoint table.

Every milestone uses these level-two sections, in order:

1. **Outcome and scope:** the user-visible exit, included profile and exclusions;
   for In Progress work, the next delivery unit and forecast review checkpoint.
2. **Design:** the selected architecture, decisions, contracts, ownership,
   dependencies, bounds and detailed capability coverage.
3. **Delivery checklist:** ordered executable units, with concrete results and
   prerequisites. Keep useful existing identifiers such as P0 or E1 stable.
4. **Acceptance checklist:** the independent observations and required checks
   that establish the milestone's exit, including applicable failure schedules.
5. **Delivered scope and evidence:** concise recorded outcomes, exact sources,
   remaining proof limits and links to the evidence owner.

Use checkboxes for actionable delivery and acceptance items. Check an item only
when its stated outcome is established; implementation and qualification have
separate items. An unchecked integration item may include implemented components.
Keep historical task state in its source record rather than another current list.
A checked implementation item never substitutes for an unchecked acceptance gate.

## Define a finite milestone

Start from the declaration and observable outcome an application or operator
needs. Name the owning operation, identities, dependencies, current authorization,
lifetime and failure/recovery boundary. Specify contracts before dependent
adapters and distinguish component evidence from installed/deployment proofs.
Link public owners instead of duplicating current interface documentation.

Define the exit scope before starting an implementation unit. New requirements
need an explicit scope decision, dependency and revised forecast; do not silently
extend the finish line. Assign later extensions to a named owner without losing
existing obligations. Transferring unfinished work does not complete the original
milestone. Preserve approved transfers and their original evidence.

For In Progress milestones, keep the next delivery, blockers, remaining review
units and estimate assumptions visible. Set a dated planning review checkpoint;
at that review publish a credible completion forecast or name the unresolved
contract/dependency and the next estimation checkpoint. Never treat review-unit
counts as elapsed-time estimates or invent dates without a capacity/dependency
basis. Planning review dates request a review; they do not schedule automation or
establish a runtime delivery commitment. Keep Planned work bounded without
pretending its prerequisite outcomes are already available.

Preserve source-attributed decisions and failures when replacing old plans. Use
[planning history](../history/roadmap.md) and immutable source links for superseded
reviews, and the existing qualification topics for executed evidence. Every
remaining obligation must be discoverable in its current milestone. Do not move
active work into history merely to shorten a file.

## Maintain the sequence

Keep one stable, descriptively named file per milestone, numbered contiguously
from `01-`, and one index row per file. Use `Planned`, `In Progress` or `Completed`
in both the header and index. Preserve completed files. Phase membership is
contiguous and exhaustive; each milestone appears once. Phase completion and
release acceptance are separate where explicitly stated, including M48 research.

When inserting, splitting or reordering work, update filenames, index rows,
phase ranges, dependency references and inbound links together. Split only
independently reviewable outcomes with explicit prerequisites. Scope and status
changes require evidence or a recorded planning decision; formatting is neither.
Update linked trackers only when the authorized work includes their modification.

## Acceptance and validation

Complete a milestone only when every required delivery and acceptance item is
closed, executed results are linked, and supported behavior and limits are
published with their public owner. Update the header and index together.
If an unmet criterion is found, reopen as In Progress, preserve earlier evidence
and identify the remaining work. Merged code, parser acceptance, planned checks,
skipped tests and component passes cannot replace required caller/recovery proof.

The existing [documentation check](../../tests/runner/docs.py) enforces directory
contents, numbering, index/status agreement, phase coverage and milestone sections
and checklists, including unique heading anchors. It checks source links as well. Preserve useful anchors or update
all inbound links; historical citations keep their source revision and limits.
Run the three [repository baseline gates](../../AGENTS.md#required-checks-before-opening-or-updating-a-pr)
before opening or updating a PR. Dependency installation is preparation; the
full handbook check remains separate from fast checks. Changes to runner inputs
also require their owning checks. Documentation validation adds no runtime proof.
