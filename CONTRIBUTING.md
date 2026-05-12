# Contributing

Thanks for your interest. This repo is maintained by one person in spare
time, so the contribution scope is deliberately narrow. Following the rules
below makes it more likely that your PR gets merged.

## In scope

- **Bug fixes** for the four shipped tools.
- **Documentation improvements**: typos, clarifications, missing examples,
  expanded caveat sections.
- **Compatibility reports**: "I ran tool X on Flydigi <model> / distro
  <name> / kernel <ver> and it worked (or didn't, with this error)." Open
  an issue and we'll extend the *Tested on* table in the top-level README.
- **CI hygiene**: tightening `shellcheck` flags, Python lint, GitHub
  Actions workflow improvements.

## Out of scope

- **Non-Flydigi device support.** The repo's scope is Flydigi gamepads on
  Linux, primarily the Vader 5 Pro. Please fork if you want to adapt for
  other vendors.
- **New unrelated tools.** Open an issue to discuss before sending a PR
  that adds a brand-new tool; otherwise it is likely to be declined.
- **Large refactors without prior discussion.** Open an issue first.
- **Feature requests for things that need padctl or another daemon to
  exist.** The repo is a collection of standalone helpers, not an
  integration platform.

## Filing a bug

Use the GitHub Issues "Bug report" template. It will ask for:

1. Which tool you were running and the exact command.
2. Controller model (Vader 5 Pro confirmed; others are best-effort).
3. Distro + version, kernel (`uname -r`).
4. What you expected vs what actually happened.
5. Relevant `journalctl -k` lines or script output.

Bug reports without a reproduction will be closed. If you have a question
rather than a confirmed bug, please use Discussions instead.

## Sending a PR

1. Fork the repo and create a topic branch.
2. Keep the diff minimal and focused on one change.
3. Match the existing shell / Python style (no rewrites for taste).
4. If you touch a tool, update its `tools/<name>/README.md` accordingly.
5. Run lint locally before pushing:
   - `shellcheck tools/**/*.sh`
   - `python -m py_compile tools/rumble-replay/replay.py`
6. Commit messages follow [Conventional
   Commits](https://www.conventionalcommits.org/): `fix:`, `docs:`,
   `chore:`, `feat:` (for in-scope feature additions only).

## Review and triage

- Issues without activity for 60 days are marked stale; after 90 days they
  are auto-closed. A comment re-opens trivially.
- The maintainer reserves the right to close any issue or PR that falls
  outside the scope above, with a short explanation.

## Code of Conduct

Participation in this project is governed by the
[Contributor Covenant 2.1](CODE_OF_CONDUCT.md). Abusive or harassing
comments will be removed and the author may be blocked from the repo.
