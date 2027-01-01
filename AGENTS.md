# Notes for AI agents (and for people reading over their shoulder)

dksh is built by one maintainer with AI help; see `CONTRIBUTING.md`. Any agent working here follows these notes; the maintainer's decision always wins.

1. Read **`ai/AGENTS.md`** first: the engineering standards shared by the maintainer's projects (correctness, ownership, testing, documentation, vendoring, conduct and privacy).
2. Then read what describes this project: `SPEC.md`, `ai/DOCUMENTATION.md` and the README. The specification says what is intended; the tests and the source say what is true now. If they disagree, say so; do not quietly change a requirement.
   What `help` says is written in `docs/source/*.md`; after changing it run `python3 tools/mkhelp.py`. Do not edit the entry lines in `src/helpdata.zig`.
3. Use the project's own build and test steps (`zig build`, `zig build test`, or what its README names). Do not claim a build or test passed unless you ran it.
4. Do not push, tag or publish unless asked.
5. The version in `build.zig.zon` is that of the build in progress. The first change after a release moves it to the next one (the next `alpha.N`, `rc.1`, or the next release number); see `docs/decisions/0009-version.md`.
