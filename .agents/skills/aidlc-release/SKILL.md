---
name: aidlc-release
description: Prepare, publish, or verify an AI-DLC Harness macOS release on GitHub. Use when tagging stable versions or release candidates, building the universal DMG, or investigating a failed release workflow.
---

# Release AI-DLC Harness

1. Check `git status --short --branch`, the remote tags, and GitHub Releases. Confirm the commit and version to ship. Update `CHANGELOG.md` and both Xcode `MARKETING_VERSION` settings for a new version. Increment `CURRENT_PROJECT_VERSION` when advancing the app version. Complete the relevant checks in [CONTRIBUTING.md](../../../CONTRIBUTING.md) before tagging.
2. Push the release commit and then its annotated tag when publication is authorized. Use `vMAJOR.MINOR.PATCH-rc.N` for candidates and `vMAJOR.MINOR.PATCH` for an authorized stable release. Start candidates at `rc.1` and increment the suffix for a changed commit. The tagged commit must contain [the release workflow](../../../.github/workflows/release.yml).
3. Find the job for the exact tag with `gh run list --workflow release.yml --branch "$tag"`. If the tag contains the release workflow and has no run or release, request a run with `gh workflow run release.yml --ref "$tag"`. Follow the run with `gh run watch "$run_id" --exit-status` and use `gh run view "$run_id" --log-failed` to diagnose failures. A corrected commit gets a new candidate tag. Inspect existing release state before rerunning a failed publication.
4. Confirm `gh release view "$tag" --json isPrerelease,isDraft,assets,url` shows a published release with a DMG and its `.sha256` file. Download both into an empty directory with `gh release download "$tag" --pattern '*.dmg*' --dir "$download_dir"`, then run `shasum -a 256 -c` against the checksum from that directory. Report the release URL, the run, and whether the actual DMG was notarized.

GitHub creates the release from the tag. Use [Publish on GitHub](../../../CONTRIBUTING.md#publish-on-github) to configure optional Developer ID signing and notarization. An ad hoc build can be identified by `-adhoc.dmg`.
