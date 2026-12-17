# Notes for coding agents

## Building and releasing

- **Pull from the remote before you build or release.** Run `git fetch origin`, then bring `main` up to date with
  `git pull --ff-only` (or `git rebase origin/main` if you have local commits). Autofix PRs and other sessions merge
  into `main` often. A build made from an out-of-date tree ships without their fixes and has to be rebuilt and
  notarized again, which costs 25 minutes or more.
- Check again right before publishing (`git fetch origin && git merge-base --is-ancestor origin/main HEAD`). If
  `origin/main` moved during the build, pull and rebuild. Never deploy the website or push from a tree behind it.
- For signed JustSee builds, inherit `ICLOUD_KVSTORE_BUNDLE_IDENTIFIER` from `project.yml` on all platforms.
  Use the project default even when TestFlight signing requires a different `PRODUCT_BUNDLE_IDENTIFIER`.
- Reuse the shared Xcode caches through `Scripts/derived-data.sh`: `build/DerivedData/debug-{mac,ios,tvos}` for
  Debug/QA and `release-{mac,ios,tvos}` for Release/TestFlight. Do not create per-feature, per-QA, or per-release
  DerivedData directories; the helper also serializes builds that share a cache.
- **Internal JustSee builds must come from the latest local workspace.** A detached signing worktree is only a
  snapshot; archive from one only after running
  `python3 Scripts/check-internal-source.py --source <build-worktree>` from the main checkout. Run it again
  immediately before uploading. It must print `OK`; if it lists differences, sync or rebuild first. This check
  includes uncommitted and untracked files and ignores only the project's signing settings.

## Verifying

- For multi-task work, batch independent edits and run one combined verification at the end. While working, use
  only the narrowest per-task check (`swift test --filter ...` or targeted static checks) and do not run a full
  compile or `Scripts/verify.sh` after each task.
- `Scripts/verify.sh` is the full check (macOS, iOS and tvOS builds, then every test). Defer full compilation and
  `Scripts/verify.sh` until the user explicitly asks to package or deploy to internal TestFlight, then run the full
  check once. If the user explicitly asks for full verification or a pull request, run `Scripts/verify.sh` once at
  that point.
- Many sessions share one Mac, so full verifies take turns: at most two run at a time (one while the Mac is already
  loaded), at low priority, and the rest wait and print `Waiting for a verify slot`. Wait for it; don't start a second
  run or work around the line. `VERIFY_DIRECT=1` skips it and is for the developer only.
- `~/Library/Caches/tvbox-verify/runs.log` has one line per run: worktree, seconds waited, seconds run, exit code.

## Local deliverables

- Unsigned iOS IPAs from local Release builds live in `build/release-unsigned/` and use the filename
  `JustSee-<version>-ios-unsigned.ipa`.

## Pull requests

- Follow [Docs/PR_STANDARD.md](Docs/PR_STANDARD.md) for every pull request you open. In short:
  - Title and description in **English and Simplified Chinese**: English first, then Chinese, in every section.
  - **Why**: the problem or need, and the issue it fixes.
  - **How**: how the change solves it, the choices a reviewer might question, and what it leaves out.
  - **Screenshots**: required for any change people can see. Before and after, on every platform that changed. Push
    them to an orphan `pr-assets/<topic>` branch, never to the pull request's branch.
  - **Checks**: what you ran and the results, including anything that failed or wasn't checked.
- Start from `.github/pull_request_template.md`. Keep its Yingxia points block at the end.
