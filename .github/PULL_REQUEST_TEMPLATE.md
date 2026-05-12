<!--
Thanks for the PR! A few things to check before submitting:

1. The change is in scope per CONTRIBUTING.md (bug fix, doc fix, lint,
   or a compatibility report). New tools / non-Flydigi support / large
   refactors need a prior issue.
2. Lint passes locally:
     shellcheck tools/**/*.sh
     python -m py_compile tools/rumble-replay/replay.py
3. If you touched a tool, its tools/<name>/README.md is updated.
-->

## What this changes

<!-- 1–3 bullet points -->

## Why

<!-- Link an issue if one exists. -->

## Test plan

- [ ] Ran the modified tool against my own hardware
- [ ] `shellcheck` / `py_compile` passes
- [ ] Documentation updated (if behavior changed)

## Compatibility note (optional)

<!--
If this PR is a compatibility report ("works on my Flydigi X"), include:
- Device model
- Distro + version
- Kernel (uname -r)
-->
