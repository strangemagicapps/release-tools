---
name: release
description: Run an app's release with release-tools. Proposes the bump level, polishes the App Store notes in the app's voice, and calls release.sh to commit and tag. Use for bump, refresh-notes, archive, internal or ship.
argument-hint: "[bump|refresh-notes|archive|internal|ship]"
disable-model-invocation: true
---

# Release

You drive `release.sh` from the release-tools submodule, usually
`Scripts/release-tools/release.sh`. If it isn't there, resolve this
skill's base directory with `realpath` (apps link it in as a symlink):
`release.sh` sits two directories above the real path. Run it from the
app's repository.
The script owns versions and tags; you bring judgement: which bump, and
what the notes say.

The step to run is `$ARGUMENTS`. If it is empty, run
`release.sh bump --dry-run` and `git tag -l 'v*'`, say where the
release stands, and ask which step to take.

## Rules

- Never create, move or delete a `v*` or `build/*` tag, edit
  `Version.xcconfig` or `release-notes/`, commit or push yourself.
  Only `release.sh` does those.
- Always run the step with `--dry-run` first and show what it would do.
- Pass `--yes` only after the person has approved that exact step in
  this conversation. Approval of one step doesn't carry to the next.
- Write notes to a file from `mktemp`, outside the repository, and hand
  it over with `--notes-file`.
- If the script prints a CloudKit schema checklist, stop. Tell the
  person to deploy the fields and run that step themselves; `--yes`
  can't confirm it.
- If the script fails, show its error and stop. Don't work around it.

## The app's voice

Read `release.config` at the repository root. `app_name` names the app.
`notes_voice`, if set, is either a description of the voice ("British
English, warm and dry") or a path to a style file in the repository;
read the file if it is one. Without it, write plain, friendly British
English.

## bump

1. Run `release.sh bump --dry-run`. It prints the version git-cliff
   chose and both draft notes.
2. Read the commits since the last `v` tag (`git log <tag>..HEAD`, or
   the whole history before the first) and the changes behind any that
   are unclear. Propose patch, minor or major with your reasons: what a
   player would notice, any breaking change, whether git-cliff's
   prefix count over- or under-states it. Ask the person to choose.
3. Rewrite the App Store draft in the app's voice:
   - Keep its section headings (What's New, Improvements, Fixes) and
     drop any that end up empty.
   - Say what changed for the person using the app, not how. No
     commit jargon, scopes, PR numbers or internal names.
   - Merge lines that describe one change; drop lines nobody outside
     the team would notice.
   - Never add a change that isn't in the commits.
   - Stay under 4,000 characters, the App Store limit.
4. Show the final notes and what you changed from the draft, and ask
   for approval or edits. Iterate until approved.
5. Write the notes to a `mktemp` file and run
   `release.sh bump <level> --yes --notes-file <file>`, giving the
   level the person chose, or no level to take git-cliff's version
   (before the first `v` tag that is `initial_tag`, v0.1.0). Report the
   version and the next step.

## refresh-notes

Use it when commits have landed since `bump`, or the notes need
another pass.

1. Run `release.sh refresh-notes --dry-run` and read the committed
   `release-notes/v<version>.md`.
2. If git-cliff's output differs, find the new commits and add only
   those to the committed notes, in the same voice. Don't rewrite lines
   the person has already approved unless asked.
3. Show the diff, get approval, then run
   `release.sh refresh-notes --yes --notes-file <file>`.

## archive

1. Run `release.sh archive --dry-run`.
2. If it says the notes differ, do the refresh-notes steps first.
3. Show the build tag it will push and the commit, and ask to go ahead.
4. Run `release.sh archive --yes --keep-notes`. `--keep-notes` stops
   it replacing the polished notes with git-cliff's draft.

## internal

An internal TestFlight build of HEAD. No version change, no notes.

1. Run `release.sh internal --dry-run`. It shows the tag, the commit
   and branch, and the commits since the last `build/*` or `internal/*`
   tag.
2. Turn those commits into a short preview of what testers will get:
   features, improvements and fixes, in plain words. Say if HEAD isn't
   on `main`, or if there are no commits since the last build.
3. Ask to go ahead, then run `release.sh internal --yes`.

## ship

1. Run `release.sh ship --dry-run`.
2. Ask the person to confirm the version is live on the App Store. A
   `v` tag closes the train, so don't ship on a guess.
3. Run `release.sh ship --yes`.
