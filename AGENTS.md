# GitHub workflow

- Commit UPCPocket-iOS changes to a development branch under `codex/` and open a pull request into `main`. For a numbered iPhone package, use `codex/ios-build-<number>` so the pull request also builds its IPA.
- Wait for the pull request's `iOS tests and packaging` job to succeed. Verify that the successful run belongs to the current pull request head and tests the current base.
- For routine changes requested by the repository owner, merge after validation using a merge commit and the verified head SHA unless the owner asks to hold the PR. GitHub's built-in auto-merge is unavailable for this private repository on its current plan, so complete the checked merge from Codex.
- Preserve the real source commits and their GitHub-linked authorship when merging.
