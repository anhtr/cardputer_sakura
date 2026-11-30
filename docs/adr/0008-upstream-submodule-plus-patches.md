# 0008. Keep M5Launcher as a pinned, unedited submodule plus patches

- **Status:** Accepted
- **Date:** 2026-11-29

## Context

We need our own launcher behavior (ADR-0007) but want to keep pulling in
upstream fixes and features with little effort, without forking and without
waiting on upstream.

## Decision

- `launcher/upstream/` is a git submodule of `bmorcelli/Launcher`, pinned to a
  release tag (3.0.0 at the start) and never edited.
- Our code lives in our own files: `launcher/sakura/` (copied in as
  `src/sakura/`), `launcher/sakura.ini` (build env `sakura-cardputer`),
  `launcher/partitions.csv`, `launcher/sakura_version.py`.
- Changes to upstream files are small `#ifdef SAKURA` hooks kept as patch
  files in `launcher/patches/`, listed in `launcher/README.md`.
- `launcher/build.sh` copies the pinned commit into a scratch checkout
  (`launcher/.build/tree`), applies the patches, adds our files and builds
  there.

## Consequences

- Updating upstream means moving the submodule to a new tag, re-running the
  build, and redoing any patch that no longer applies. `launcher/README.md`
  lists the upstream functions our code relies on, to check on each update.
- Our changes stay visible as a short list.
- The repo stays one project: Sakura, the launcher and the apps share CI and
  releases.

## Alternatives considered

- **A GitHub fork.** A fork of a public repo must stay public, and merges mix
  our changes into upstream's files.
- **A separate private copy of upstream, used as a submodule.** Works, but
  needs a second repo and merges inside it.
- **Copying upstream code by hand.** Each update becomes a manual port.
