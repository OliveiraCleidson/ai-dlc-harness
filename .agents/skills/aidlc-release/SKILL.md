---
name: aidlc-release
description: Update the AI-DLC Harness changelog and prepare or publish stable macOS releases and release candidates. Use for Unreleased updates, release commits and tags, or targeted GitHub Actions release verification.
---

# Release AI-DLC Harness

## Update the changelog

1. Check the worktree, remote branch and tags, and the latest published stable GitHub release with `gh release view --json tagName,isDraft,isPrerelease,url`. Confirm that the stable tag is an ancestor of the target commit. Inspect `git log --format='%h %s%n%b' "$base..$target"` and `git diff "$base" "$target"` so changes integrated through merges are covered. For an `Unreleased` update, also inspect changes in the current worktree that belong to the requested scope.
2. Update `CHANGELOG.md` in English. Preserve published sections and use the existing `Added`, `Changed`, and `Fixed` headings as appropriate. For a changelog-only request, stop after checking the diff.
3. For a stable release, move the entries shipping in the target commit into `## [X.Y.Z] - YYYY-MM-DD` and add its GitHub release link. Keep `## Unreleased` at the top for items still pending. For a release candidate, keep its entries under `Unreleased` for the stable release.

## Prepare and push an authorized release

1. Match the numeric tag version to both `MARKETING_VERSION` settings in `apps/macos/AIDLC.xcodeproj/project.pbxproj` and increment both `CURRENT_PROJECT_VERSION` settings when advancing the app version. Run the checks relevant to the release in [CONTRIBUTING.md](../../../CONTRIBUTING.md). Keep the release commit scoped to the changes authorized for this release.
2. Confirm the exact commit to publish and that it contains [the release workflow](../../../.github/workflows/release.yml). Push the release commit to the target branch, then push its annotated tag explicitly. Use `vMAJOR.MINOR.PATCH` for stable releases and `vMAJOR.MINOR.PATCH-rc.N` for candidates. Start at `rc.1` and use the next candidate tag for a corrected commit. Preserve existing published tags.
3. Verify the remote tag resolves to that commit with `git ls-remote origin "refs/tags/$tag" "refs/tags/$tag^{}"` and compare the peeled SHA with `git rev-parse "$tag^{commit}"`. This is the routine stopping point. The tag push starts GitHub Actions in the background. Report the tag, commit, and workflow link, and say that publication is pending verification.

## Verify publication when required

Investigate when the user asks to wait or verify, a dependent task needs the published DMG, or a failure or missing run has been reported. Use one status lookup with `gh run list --workflow release.yml --branch "$tag" --commit "$commit" --json databaseId,status,conclusion,url` or check the published release with `gh release view "$tag" --json isPrerelease,isDraft,assets,url`. Use `gh run watch "$run_id" --exit-status` only when completion is required and the matching run is still active.

- For a known failure, inspect `gh run view "$run_id" --log-failed` and check the release and its assets before deciding whether to retry. For an authorized publication, dispatch `gh workflow run release.yml --ref "$tag"` only after confirming that the trigger was missed and that GitHub had time to register it.
- To confirm publication, verify that `isDraft` is `false`, the candidate flag matches the tag, and the DMG and its matching `.sha256` file are present. When the task needs the installer or actual artifact verification, download those files to an empty directory and run `shasum -a 256 -c` against the checksum there. Use `xcrun stapler validate` on the downloaded DMG when notarization must be verified. The default package has `-adhoc.dmg` in its name. [Signing and notarization](../../../CONTRIBUTING.md#publish-on-github)
