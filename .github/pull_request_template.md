## BLUF
<!-- Select one. Each PR should do one thing. Prefer pure refactoring or pure functional changes — mixing the two makes diffs harder to review, bisects harder to run, and rollbacks harder to reason about. If you can split it, split it. -->
- [ ] Pure refactoring — moves, renames, restructures, or reformats code without changing behavior
- [ ] Bug fix — corrects incorrect behavior, no new features
- [ ] New feature — adds new functionality, no refactoring mixed in
- [ ] Config / tooling / CI — changes to build, lint, test, or deploy infrastructure
- [ ] Documentation only — no code changes
- [ ] Mixture — refactoring and functional changes in the same PR (NOT RECOMMENDED, explain below why this can't be split into separate PRs)

## Description
<!-- Provide a clear and concise description of the problem and your solution. -->
<!-- For the benefit of the community, do not assume prior context. -->

**Problem:**
<!-- Describe what is currently broken or what feature is missing. -->

**Solution:**
<!-- Describe the changes you made and why you chose this implementation. -->

## Related Issues
<!-- Link to the GitHub issue or discussion that this PR addresses. -->
- Fixes #
- Related #

## Type of Change
<!-- Please delete options that are not relevant. -->
- [ ] Bug fix (non-breaking change which fixes an issue)
- [ ] New feature (non-breaking change which adds functionality)
- [ ] Breaking change (fix or feature that would cause existing functionality to change)
- [ ] Documentation, tests, or internal tooling update (no user-facing behavior change)

## Testing Plan
<!-- Describe the tests you ran to verify your changes. Required for all non-trivial PRs. -->

### Unit Tests
- [ ] I have added or updated unit tests for my change.
- [ ] All new and existing tests passed locally.
<!-- Paste a summary of passed test results here if applicable -->

### Manual Verification
<!-- Provide instructions or steps to manually test your changes. Include logs or screenshots if applicable. -->

### Screenshots
<!-- Required when the change can be seen on screen: the same page before and after, with one line on what changed. Delete this section otherwise. -->
<!-- Use synthetic/simulator data. Never show real personal feeds, account names, credentials, or local paths. Images go on the `docs/pr-screenshots` branch, not in the diff. -->
| Before | After |
|---|---|
|  |  |

## Checklist
- [ ] I have read the `CONTRIBUTING.md` document.
- [ ] I have performed a self-review of my own code.
- [ ] My code follows the code style guidelines of this project.
- [ ] I have commented my code, particularly in hard-to-understand areas.
