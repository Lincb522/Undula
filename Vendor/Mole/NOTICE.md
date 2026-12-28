# Mole CLI preview component

This directory includes unmodified source files from [tw93/Mole V1.78.0](https://github.com/tw93/Mole/tree/4dd5c5a7cd04e9e3d9f1d7a4c912fc546a0b938b) by Tw93 and Mole contributors. See [LICENSE](LICENSE) for the GNU GPL version 3 and [TRADEMARK.md](TRADEMARK.md) for the project's trademark policy. Undula is an independent integration.

The upstream files are bin/clean.sh, lib/core, and lib/clean. The source is shipped directly, with no compilation or installer. Undula's preview.sh and preview.sb were added on 2026-12-28 for this component and are also provided under GPL-3.0. The wrapper uses the clean command's dry-run path, suppresses privileged and unrelated sections, writes bookkeeping to a private temporary workspace, and exchanges the upstream NUL-delimited preview format. The profile disallows network connections and filesystem changes outside the workspace except /dev/null.

The host runs preview.sh as a separate command with an isolated environment. It does not run the upstream permanent cleanup command or install shell aliases. Review the ledger protocol and protections before changing the pinned release.
