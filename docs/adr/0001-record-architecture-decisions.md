# 0001. Record architecture decisions

- **Status:** Accepted
- **Date:** 2026-11-30

## Context

The project grew from a self-updating firmware into a launcher plus a guest
firmware in a few days, with many choices made in conversation: safety
trade-offs, what is protected, what risks the owner accepts on this one
device. Coding agents do most of the work and start each session without that
history, so they re-ask settled questions or undo decisions without knowing
why they were made.

## Decision

Record each significant decision as a short Markdown file in `docs/adr/`
(context, decision, consequences, alternatives). ADRs 0002 to 0012 record
the decisions made before this one, after the fact.

## Consequences

- Agents and the owner can see why the code is the way it is before
  changing it. `CLAUDE.md` points agents here.
- A changed decision gets a new ADR that supersedes the old one, so the
  history stays readable.
- Writing an ADR is part of any change that makes such a decision.

## Alternatives considered

- **Only `CLAUDE.md` and the READMEs.** They say what the rules are, not why,
  and they get rewritten as things change, so the reasons are lost.
- **Commit messages and PR descriptions.** They hold the reasons but are hard
  to find later and are spread over many places.
