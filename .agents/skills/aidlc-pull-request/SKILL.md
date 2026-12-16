---
name: aidlc-pull-request
description: Prepare, open, or update an English pull request for AI-DLC Harness. Use for PR titles and bodies, branch and diff checks, validation summaries, and publishing to GitHub.
---

# Pull requests for AI-DLC Harness

Write for a reviewer who has not followed the work. Explain what problem the change solves, what the reviewer should inspect, and what was verified. Read the [contributor guide](../../../CONTRIBUTING.md) and use the repository's PR template if one is present.

## Confirm the scope

- Verify the target repository, push remote, head branch, and base. AI-DLC Harness normally targets `main`. Honor the base requested by the user or already set on the PR.
- Refresh the base from the target remote and inspect the committed diff from its merge base with the head. Check for an open PR for that head branch, including its owner for a fork. Update a matching PR when authorized.
- Preserve unrelated changes, staged work, and the current checkout. Keep uncommitted work out of the PR description. If publishing would require moving existing work, reconciling a diverged head, or choosing between conflicting targets, resolve that before pushing.
- Match the requested action. A request to draft a PR body stays local. A request to open a PR authorizes publishing the reviewed head. Comments, merge, and branch deletion require their own authorization.

## Write the PR in English

Use a short title that names the outcome and follows the English Conventional Commit style used by the repository. Scale the description to the change. Start with the problem and outcome, then explain the user-facing behavior or technical decisions that matter to the review. Include compatibility, migrations, rollback, or deployment notes when they affect the delivery.

```markdown
## Summary

## Changes

## Validation
```

Fill each section you include. In **Validation**, record the commands or scenarios actually run and their results. Use the [verification guide](../../../CONTRIBUTING.md#run-the-checks) to select checks. For Go workflow or import changes, cover the relevant helper regression. For macOS changes, build the app and verify the affected route. State when a scenario used agent fixtures, a real provider, or manual verification. Disclose relevant checks that failed or were skipped. For documentation changes, report the documentation checks you ran.

Keep evidence in the PR body as concise results or links to existing GitHub checks or artifacts that reviewers can access. For visual changes, link an available sanitized preview if it clarifies the behavior. Keep generated logs, screenshots, and other evidence out of the repository. Strip credentials, personal data, and machine-specific paths from anything shared.

## Publish and verify

Use the available GitHub integration or `gh`. When using `gh`, put the exact multiline body in a temporary file outside the checkout. Pass it with `--body-file` and remove the temporary file when finished. Publish only the reviewed head to the verified remote.

```sh
gh pr create --repo "$pr_repo" --base "$pr_base" --head "$pr_head" \
  --title "$pr_title" --body-file "$pr_body_file"

gh pr edit "$pr_number" --repo "$pr_repo" --title "$pr_title" \
  --body-file "$pr_body_file"
```

Choose draft or ready for review according to the request and the state of the work. After creating or editing, verify the title, body, base, head SHA, changed files, and draft state on GitHub. Share the PR URL and any remaining validation.

For an authorized merge, verify the reviewed head and required checks first. Confirm the PR is merged and the result is on the target branch.
