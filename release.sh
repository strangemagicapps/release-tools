#!/usr/bin/env bash
# release.sh — Versioning and release workflow shared by Strange Magic apps.
#
# Run it from anywhere inside an app's repository; it works from the
# repository root. The app describes itself in `release.config` at that
# root (see release.config.example), and its version lives in
# `Version.xcconfig`. The git-cliff configs sit beside this script.
#
# Six subcommands. Run them independently — bumping the version, refreshing
# notes, checking the CloudKit schema, and producing a build are deliberately
# separate actions.
#
#   release.sh bump [patch|minor|major]
#       Decide the next version number. Edits Version.xcconfig, writes
#       App Store notes, commits, pushes. Does NOT trigger a build.
#
#   release.sh refresh-notes
#       Reconcile release-notes/v<version>.md with git-cliff when the two
#       differ — whether commits have landed since the last bump or you've
#       edited the notes by hand. Shows the diff and prompts to refresh
#       (commits/pushes `chore(release): refresh v<version> notes`), keep the
#       committed notes, or abort. Does NOT trigger a build. Same check
#       `archive` runs internally — use this to handle it without committing
#       to an archive in the same breath.
#
#   release.sh check-schema
#       Diff the SwiftData schema files named by `schema_paths` in
#       release.config against the last shipped v-tag and list any
#       newly-added `@Model` stored properties as a CloudKit-dashboard
#       checklist. Advisory; meant to catch missed schema deploys before
#       TestFlight. Same check `archive` runs internally. Apps without
#       `schema_paths` skip it.
#
#   release.sh archive
#       Ask Xcode Cloud to produce a submittable archive of whatever is
#       on HEAD, using the current MARKETING_VERSION. Pushes a
#       build/<version>-<n> tag; Xcode Cloud's App Store workflow must be
#       configured to watch that tag pattern. Does NOT change the version.
#       Run as often as needed (pre-submission checks, re-archives after
#       rejection, rebuilds of older versions from their ship tag, etc.).
#       If the committed release-notes/v<version>.md file differs from
#       git-cliff output — because commits have landed since the last bump,
#       or because you've edited the notes by hand — archive shows the diff
#       and prompts you to refresh, keep the committed notes, or abort.
#
#   release.sh internal
#       Ask Xcode Cloud for an internal TestFlight build of HEAD. Pushes
#       an internal/<date>.<n> tag; Xcode Cloud's internal workflow must
#       watch that tag pattern. Changes no version and needs no notes.
#
#   release.sh ship
#       Mark that the current MARKETING_VERSION actually shipped. Pushes
#       a v<version> tag, which triggers the GitHub Release workflow.
#
# All six accept --dry-run. For scripted runs (a Claude Code skill, say):
#
#   --yes               Answer yes at every confirmation prompt. At the
#                       refresh/keep/abort notes prompt that means refresh,
#                       unless --keep-notes is given. It never confirms a
#                       CloudKit schema deploy: that stays a human answer.
#   --keep-notes        Keep the committed notes at the refresh/keep/abort
#                       prompt (refresh-notes, archive).
#   --notes-file <path> Commit this file as release-notes/v<version>.md
#                       instead of the git-cliff output (bump,
#                       refresh-notes). Keep it outside the repository.
#
# Without these, every prompt behaves as before. See RELEASING.md beside
# this script for worked examples.

set -euo pipefail

# ── Locations ───────────────────────────────────────────────────────────────

# The directory holding this script and the git-cliff configs, so the script
# works when an app runs it through its submodule path.
TOOLS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CLIFF_CONFIG="$TOOLS_DIR/cliff.toml"
CLIFF_APPSTORE_CONFIG="$TOOLS_DIR/cliff-appstore.toml"

# How to name this script in hints, as the user ran it.
SELF="$0"

# ── Output helpers ──────────────────────────────────────────────────────────

red()   { printf "\033[0;31m%s\033[0m\n" "$*"; }
green() { printf "\033[0;32m%s\033[0m\n" "$*"; }
blue()  { printf "\033[0;34m%s\033[0m\n" "$*"; }
bold()  { printf "\033[1m%s\033[0m\n" "$*"; }

die() { red "Error: $*"; exit 1; }

usage() {
    cat <<EOF
Usage: $(basename "$0") <command> [options]

Commands:
  bump [patch|minor|major]   Bump MARKETING_VERSION, commit, push. No build.
  refresh-notes              Refresh release-notes/v<version>.md if stale. No build.
  check-schema               List @Model properties added since the last ship tag.
  archive                    Push build/<version>-<n> tag. Triggers Xcode Cloud.
  internal                   Push internal/<date>.<n> tag. Internal TestFlight build.
  ship                       Push v<version> tag. Triggers GitHub Release.

Options:
  --dry-run                  Show what would happen without making changes.
  --yes                      Answer yes at every confirmation prompt (never
                             the CloudKit schema prompt).
  --keep-notes               Keep committed notes at the refresh/keep/abort
                             prompt (refresh-notes, archive).
  --notes-file <path>        Commit this file as the release notes (bump,
                             refresh-notes). Keep it outside the repository.
  -h, --help                 Show this message.

See RELEASING.md in $TOOLS_DIR for the full workflow and worked examples.
EOF
    exit "${1:-1}"
}

# ── App configuration ───────────────────────────────────────────────────────

# Prints the value of <key> from release.config: the rest of a
# `key = value` line, trimmed, with one pair of surrounding double quotes
# removed. Lines starting with # are comments. The last match wins; a
# missing key prints nothing.
config_get() {
    local key="$1"
    sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" release.config \
        | tail -1 \
        | sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/'
}

# Moves to the app's repository root and reads release.config.
load_app_config() {
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null) \
        || die "not inside a git repository. Run this from the app's repository."
    cd "$root"

    [[ -f release.config ]] \
        || die "no release.config at $root. Copy release.config.example from $TOOLS_DIR and fill it in."
    [[ -f Version.xcconfig ]] \
        || die "no Version.xcconfig at $root."

    APP_NAME=$(config_get app_name)
    [[ -n "$APP_NAME" ]] \
        || die "release.config has no app_name."
    SCHEMA_PATHS=$(config_get schema_paths)
    CLOUDKIT_CONTAINER=$(config_get cloudkit_container)
}

# ── Shared helpers ──────────────────────────────────────────────────────────

current_version() {
    grep "^MARKETING_VERSION" Version.xcconfig \
        | head -1 \
        | awk -F '=' '{print $2}' \
        | tr -d ' '
}

require_clean_tree() {
    [[ -z "$(git status --porcelain)" ]] \
        || die "working tree is not clean. Commit or stash changes first."
}

# Dies unless HEAD is the main branch. Every commit this script makes is
# pushed to main, so it must be made there.
# Args: <message prefix>
require_on_main() {
    local branch
    branch=$(git symbolic-ref --quiet --short HEAD 2>/dev/null || echo "detached HEAD")
    [[ "$branch" == "main" ]] \
        || die "$1 must happen on main (currently on '$branch')"
}

require_git_cliff() {
    command -v git-cliff &>/dev/null \
        || die "git-cliff is not installed. brew install git-cliff"
}

# Asks a yes/no question. With --yes it answers yes without reading.
# Args: <prompt>
# Returns 0 for yes, 1 for anything else.
confirm() {
    local prompt="$1" answer
    if $ASSUME_YES; then
        echo "$prompt y (--yes)"
        return 0
    fi
    # Without a terminal, `read` hits end of input: fail as the old bare
    # `read` did under `set -e`, rather than carry on as if told no.
    read -r -p "$prompt " answer \
        || die "no answer to \"$prompt\" (no terminal?). Run it in a terminal, or pass --yes."
    [[ "$answer" =~ ^[Yy]$ ]]
}

# Checks --notes-file before anything is changed: it must exist, hold
# something, and sit outside the repository (inside, it would dirty the
# tree that every subcommand requires clean).
check_notes_file() {
    [[ -f "$NOTES_FILE" ]] || die "--notes-file $NOTES_FILE does not exist."
    [[ -s "$NOTES_FILE" ]] || die "--notes-file $NOTES_FILE is empty."
    case "$NOTES_FILE" in
        "$PWD"/*) die "--notes-file must sit outside the repository (try a file from mktemp)." ;;
    esac
}

# A lower-case, file-name-safe form of the app name, for temporary files.
temp_prefix() {
    printf '%s' "$APP_NAME" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9' '-'
}

# ── bump ────────────────────────────────────────────────────────────────────

cmd_bump() {
    local force_bump=""
    local dry_run=false

    for arg in "$@"; do
        case "$arg" in
            patch|minor|major) force_bump="$arg" ;;
            --dry-run)         dry_run=true ;;
            -h|--help)         usage 0 ;;
            *)                 usage ;;
        esac
    done

    require_on_main "bumps"
    require_clean_tree
    require_git_cliff

    local new_version
    if [[ -n "$force_bump" ]]; then
        local last major minor patch current
        # Before the first ship tag, count from the version in the
        # xcconfig rather than from 0.0.0.
        last=$(git describe --tags --match "v[0-9]*.[0-9]*.[0-9]*" --abbrev=0 2>/dev/null || echo "v$(current_version)")
        current="${last#v}"
        IFS='.' read -r major minor patch <<< "$current"
        major=${major:-0}; minor=${minor:-0}; patch=${patch:-0}
        case "$force_bump" in
            major) major=$((major + 1)); minor=0; patch=0 ;;
            minor) minor=$((minor + 1)); patch=0 ;;
            patch) patch=$((patch + 1)) ;;
        esac
        new_version="${major}.${minor}.${patch}"
        blue "Bump type: $force_bump (forced)"
    else
        new_version=$(git-cliff --config "$CLIFF_CONFIG" --bumped-version 2>/dev/null | sed 's/^v//')
        [[ -n "$new_version" && "$new_version" != "null" ]] \
            || die "could not determine next version. Any conventional commits since the last tag?"
        blue "Bump type: auto-detected from conventional commits"
    fi

    local new_tag="v${new_version}"
    local prev_version
    prev_version=$(current_version)

    echo ""
    bold "Version: $prev_version → $new_version (ship tag will be: $new_tag)"
    echo ""

    blue "── Draft GitHub release notes ──"
    echo ""
    git-cliff --config "$CLIFF_CONFIG" --unreleased --strip header --tag "$new_tag"
    echo ""
    blue "── Draft App Store notes ──"
    echo ""
    git-cliff --config "$CLIFF_APPSTORE_CONFIG" --unreleased --strip header --tag "$new_tag"
    echo ""

    if [[ -n "$NOTES_FILE" ]]; then
        blue "── App Store notes to commit (from $NOTES_FILE) ──"
        echo ""
        cat "$NOTES_FILE"
        echo ""
    fi

    if $dry_run; then
        blue "Dry run complete — no changes made."
        return 0
    fi

    confirm "Bump MARKETING_VERSION to $new_version? [y/N]" \
        || { echo "Aborted."; return 0; }

    sed -i '' "s/^MARKETING_VERSION = .*/MARKETING_VERSION = ${new_version}/" Version.xcconfig
    green "Updated Version.xcconfig → $new_version"

    local notes_file="release-notes/${new_tag}.md"
    mkdir -p release-notes
    if [[ -n "$NOTES_FILE" ]]; then
        cp "$NOTES_FILE" "$notes_file"
        green "Wrote App Store notes from $NOTES_FILE → $notes_file"
    else
        git-cliff --config "$CLIFF_APPSTORE_CONFIG" --unreleased --strip header --tag "$new_tag" > "$notes_file"
        green "Wrote App Store notes → $notes_file"
    fi

    git add Version.xcconfig "$notes_file"
    git commit -m "chore(release): prepare ${new_tag}"
    git push origin main
    green "Pushed bump commit to main"

    echo ""
    bold "Bumped to $new_version."
    echo "Next: $SELF archive   (produces a submittable build)"
    echo "Then: $SELF ship      (only once it has actually shipped)"
}

# ── Release-notes helper ────────────────────────────────────────────────────

# Check release-notes/v<version>.md against what git-cliff would produce now.
# If they differ — either because commits have landed since 'bump' or because
# the notes were hand-edited — prompt to refresh, keep, or abort. Shared by
# `archive` and `refresh-notes`.
#
# Args: <version> [quiet|verbose] [dry_run_bool]
# Returns:
#   0  proceed (notes matched, were refreshed, kept as-is, or no file exists)
#   1  the user chose to abort
refresh_release_notes_if_stale() {
    local version="$1"
    local mode="${2:-quiet}"
    local dry_run="${3:-false}"

    local notes_file="release-notes/v${version}.md"
    if [[ ! -f "$notes_file" ]]; then
        [[ "$mode" == "verbose" ]] \
            && blue "No $notes_file yet — run 'bump' first."
        return 0
    fi

    require_git_cliff

    local tmp_notes
    tmp_notes=$(mktemp -t "$(temp_prefix)-release-notes.XXXXXX")
    git-cliff --config "$CLIFF_APPSTORE_CONFIG" --unreleased --strip header \
              --tag "v${version}" > "$tmp_notes"

    if cmp -s "$tmp_notes" "$notes_file"; then
        rm -f "$tmp_notes"
        [[ "$mode" == "verbose" ]] \
            && green "$notes_file is already up to date."
        return 0
    fi

    echo ""
    blue "Release notes at $notes_file differ from generated output."
    echo "This happens when commits have landed since 'bump', or when you've"
    echo "edited the notes by hand. Diff (committed → generated):"
    echo ""
    diff "$notes_file" "$tmp_notes" || true
    echo ""

    if $dry_run; then
        blue "Dry run: notes differ from generated output."
        rm -f "$tmp_notes"
        return 0
    fi

    local choice
    if $KEEP_NOTES; then
        choice=k
        echo "Keeping the committed notes (--keep-notes)."
    elif $ASSUME_YES; then
        choice=r
        echo "Refreshing from git-cliff (--yes)."
    else
        echo "  [r] refresh from git-cliff (overwrite the committed notes)"
        echo "  [k] keep the committed notes and continue"
        echo "  [a] abort"
        read -r -p "Choice? [r/k/a] " choice
    fi
    case "$choice" in
        [Rr])
            # Refreshing commits and pushes to main. Elsewhere (a feature
            # branch, or an old v-tag checked out to rebuild it) only
            # keep or abort make sense.
            ( require_on_main "refreshing the notes" ) || {
                rm -f "$tmp_notes"
                die "switch to main to refresh the notes, or keep them (k, or --keep-notes)."
            }
            mv "$tmp_notes" "$notes_file"
            git add "$notes_file"
            git commit -m "chore(release): refresh v${version} notes"
            git push origin main
            green "Refreshed $notes_file and pushed to main."
            return 0
            ;;
        [Kk])
            rm -f "$tmp_notes"
            green "Keeping edited notes at $notes_file."
            return 0
            ;;
        *)
            rm -f "$tmp_notes"
            return 1
            ;;
    esac
}

# ── CloudKit schema helper ──────────────────────────────────────────────────

# Diff the SwiftData schema files named by `schema_paths` in release.config
# against the last shipped v-tag and list any `var <name>: <type>`
# declarations that have been added inside an `@Model` class. CloudKit's
# Production schema must be edited manually in the dashboard *before* a
# TestFlight build referencing the new field; otherwise
# `CKModifyRecordsOperation` is rejected atomically and *all* iCloud sync
# silently breaks.
#
# Advisory only. False positives (e.g. computed properties) are cheap.
# Apps without `schema_paths` skip the check.
#
# Args: <mode: quiet|verbose> <dry_run_bool>
# Returns:
#   0  no added fields, no schema configured, or user confirmed deployment
#   1  fields are listed and the user declined to confirm
check_cloudkit_schema() {
    local mode="${1:-quiet}"
    local dry_run="${2:-false}"

    if [[ -z "$SCHEMA_PATHS" ]]; then
        blue "Schema check not configured (no schema_paths in release.config) — skipping."
        return 0
    fi

    local last_tag
    last_tag=$(git tag -l "v[0-9]*.[0-9]*.[0-9]*" --sort=-v:refname | head -1 || true)
    if [[ -z "$last_tag" ]]; then
        [[ "$mode" == "verbose" ]] \
            && blue "No shipped v-tag yet — nothing to compare schema against."
        return 0
    fi

    # schema_paths may hold several space-separated pathspecs.
    local pathspecs=()
    read -r -a pathspecs <<< "$SCHEMA_PATHS"

    local diff_output
    diff_output=$(git diff "$last_tag"..HEAD -U9999 -- \
        "${pathspecs[@]}" 2>/dev/null || true)
    if [[ -z "$diff_output" ]]; then
        [[ "$mode" == "verbose" ]] \
            && green "No SwiftData schema changes since $last_tag."
        return 0
    fi

    # Walk the unified diff, tracking which @Model class each line belongs
    # to. Emit (class, name, type) for every `+` line that looks like a
    # stored-property declaration. Avoid 3-arg `match` (gawk-only) so this
    # works with BSD awk on macOS.
    local added
    added=$(printf '%s\n' "$diff_output" | awk '
        /^diff --git/   { current_class=""; next }
        /^index /       { next }
        /^--- /         { next }
        /^\+\+\+ /      { next }
        /^@@/           { next }
        {
            marker  = substr($0, 1, 1)
            content = substr($0, 2)

            if (content ~ /@Model[[:space:]].*class[[:space:]]+[A-Za-z_][A-Za-z0-9_]*/) {
                line = content
                sub(/.*class[[:space:]]+/, "", line)
                sub(/[^A-Za-z0-9_].*$/, "", line)
                current_class = line
            }

            if (marker == "+" && current_class != "" \
                && content ~ /[[:space:]]var[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*:/) {
                line = content
                sub(/.*[[:space:]]var[[:space:]]+/, "", line)
                name = line
                sub(/[[:space:]]*:.*$/, "", name)
                type = line
                sub(/^[^:]*:[[:space:]]*/, "", type)
                sub(/[[:space:]]*[={].*$/, "", type)
                sub(/[[:space:]]+$/, "", type)
                print current_class "\t" name "\t" type
            }
        }
    ')

    if [[ -z "$added" ]]; then
        [[ "$mode" == "verbose" ]] \
            && green "No new @Model stored properties since $last_tag."
        return 0
    fi

    echo ""
    red "⚠ The following SwiftData properties have been added since $last_tag:"
    while IFS=$'\t' read -r cls name type; do
        [[ -n "$cls" ]] || continue
        echo "  - CD_${cls}.CD_${name}  (${type})"
    done <<< "$added"
    echo ""
    local container="$CLOUDKIT_CONTAINER"
    [[ -n "$container" ]] || container="the app's iCloud container"
    echo "Before archiving:"
    echo "  1. Open CloudKit Dashboard → $container → Schema → Development"
    echo "  2. Add each field above to its record type (use the CD_ prefixed name)"
    echo "  3. Deploy schema changes to Production"
    echo "  4. Re-run this check to confirm"
    echo ""

    if $dry_run; then
        blue "Dry run: would prompt for CloudKit schema confirmation."
        return 0
    fi

    # Only a person can say the dashboard has been updated, so --yes
    # doesn't answer this one.
    if $ASSUME_YES; then
        red "--yes can't confirm a CloudKit schema deploy. Deploy the fields, then run this step yourself without --yes."
        return 1
    fi

    read -r -p "Have you deployed these fields to CloudKit Production? [y/N] " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || return 1
    return 0
}

# ── check-schema ────────────────────────────────────────────────────────────

cmd_check_schema() {
    local dry_run=false
    for arg in "$@"; do
        case "$arg" in
            --dry-run) dry_run=true ;;
            -h|--help) usage 0 ;;
            *)         usage ;;
        esac
    done

    check_cloudkit_schema verbose "$dry_run" \
        || { echo "Aborted."; return 0; }
}

# ── archive ─────────────────────────────────────────────────────────────────

cmd_archive() {
    local dry_run=false
    for arg in "$@"; do
        case "$arg" in
            --dry-run) dry_run=true ;;
            -h|--help) usage 0 ;;
            *)         usage ;;
        esac
    done

    require_clean_tree

    local version
    version=$(current_version)
    [[ -n "$version" ]] \
        || die "could not read MARKETING_VERSION from Version.xcconfig"

    # Release notes are frozen at bump time. If any commits have landed since,
    # the committed notes file no longer reflects what's actually in the build.
    refresh_release_notes_if_stale "$version" quiet "$dry_run" \
        || die "aborting — re-run after deciding on the notes."

    # New @Model stored properties require the CloudKit Production schema to
    # be updated manually before TestFlight — otherwise all iCloud sync stalls
    # atomically. Advisory check, identical to `check-schema` subcommand.
    check_cloudkit_schema quiet "$dry_run" \
        || die "aborting — re-run after deploying the CloudKit schema."

    # Make sure any remote build tags are visible before picking the next number.
    git fetch --tags --quiet origin 2>/dev/null || true

    # Refuse to archive on a shipped train — but only when on main.
    # Detached-HEAD checkouts at an old v-tag are a legitimate
    # "rebuild this older shipped version" workflow (see RELEASING.md),
    # so we let them through.
    local on_branch
    on_branch=$(git symbolic-ref --quiet --short HEAD 2>/dev/null || echo "")
    if [[ "$on_branch" == "main" ]] && git rev-parse "v${version}" &>/dev/null; then
        die "v${version} has already shipped (v${version} tag exists). MARKETING_VERSION in Version.xcconfig still reads ${version}, so a new archive would collide with the published version on App Store Connect.

Run '$SELF bump [patch|minor|major]' to start the next train, then re-run archive.

(If you're rebuilding an older shipped version, check out its v-tag first: 'git checkout v${version}' — the guard only fires on main.)"
    fi

    local highest next tag
    # `grep` exits 1 when no build tags exist yet (first archive for this
    # version). Under `set -euo pipefail` that would silently kill the script
    # right after the notes-refresh commit. `|| true` lets an empty result
    # fall through to ${highest:-0} below.
    highest=$(git tag -l "build/${version}-*" \
                | sed "s|build/${version}-||" \
                | grep -E '^[0-9]+$' \
                | sort -n \
                | tail -1 || true)
    next=$(( ${highest:-0} + 1 ))
    tag="build/${version}-${next}"

    local head_sha head_subject
    head_sha=$(git rev-parse --short HEAD)
    head_subject=$(git log -1 --pretty=%s)

    echo ""
    bold "Archive request"
    echo "  Tag:     $tag"
    echo "  Commit:  $head_sha — $head_subject"
    echo "  Version: $version (from Version.xcconfig at HEAD)"
    echo ""
    echo "Xcode Cloud's App Store workflow must be set to trigger on"
    echo "tags matching 'build/*'. If it isn't, this tag will push but"
    echo "no build will run."
    echo ""

    if $dry_run; then
        blue "Dry run complete — no tag created."
        return 0
    fi

    confirm "Create and push $tag? [y/N]" \
        || { echo "Aborted."; return 0; }

    git tag -a "$tag" -m "Archive ${tag} from ${head_sha}"
    git push origin "$tag"
    green "Pushed $tag."
}

# ── internal ────────────────────────────────────────────────────────────────

cmd_internal() {
    local dry_run=false
    for arg in "$@"; do
        case "$arg" in
            --dry-run) dry_run=true ;;
            -h|--help) usage 0 ;;
            *)         usage ;;
        esac
    done

    require_clean_tree

    # An internal build syncs with the same CloudKit Production schema as
    # any other TestFlight build, so the same check applies.
    check_cloudkit_schema quiet "$dry_run" \
        || die "aborting — re-run after deploying the CloudKit schema."

    git fetch --tags --quiet origin 2>/dev/null || true

    # One series of tags per day: internal/2026-12-04.1, .2, ...
    local today highest next tag
    today=$(date +%Y-%m-%d)
    highest=$(git tag -l "internal/${today}.*" \
                | sed "s|internal/${today}\.||" \
                | grep -E '^[0-9]+$' \
                | sort -n \
                | tail -1 || true)
    next=$(( ${highest:-0} + 1 ))
    tag="internal/${today}.${next}"

    local head_sha head_subject branch previous
    head_sha=$(git rev-parse --short HEAD)
    head_subject=$(git log -1 --pretty=%s)
    branch=$(git symbolic-ref --quiet --short HEAD 2>/dev/null || echo "detached HEAD")
    previous=$(git tag --merged HEAD --sort=-creatordate -l "build/*" "internal/*" | head -1 || true)

    echo ""
    bold "Internal build request"
    echo "  Tag:     $tag"
    echo "  Commit:  $head_sha — $head_subject ($branch)"
    echo "  Version: $(current_version) (from Version.xcconfig at HEAD)"
    echo ""
    if [[ -n "$previous" ]]; then
        echo "Commits since $previous:"
        git log --no-merges --format='  %h %s' "$previous..HEAD"
    else
        echo "No earlier build/* or internal/* tag: this build covers the whole history."
    fi
    echo ""
    echo "Xcode Cloud's internal TestFlight workflow must be set to trigger"
    echo "on tags matching 'internal/*'. If it isn't, this tag will push but"
    echo "no build will run."
    echo ""

    if $dry_run; then
        blue "Dry run complete — no tag created."
        return 0
    fi

    confirm "Create and push $tag? [y/N]" \
        || { echo "Aborted."; return 0; }

    git tag -a "$tag" -m "Internal build ${tag} from ${head_sha}"
    git push origin "$tag"
    green "Pushed $tag."
}

# ── refresh-notes ───────────────────────────────────────────────────────────

cmd_refresh_notes() {
    local dry_run=false
    for arg in "$@"; do
        case "$arg" in
            --dry-run) dry_run=true ;;
            -h|--help) usage 0 ;;
            *)         usage ;;
        esac
    done

    require_clean_tree

    local version
    version=$(current_version)
    [[ -n "$version" ]] \
        || die "could not read MARKETING_VERSION from Version.xcconfig"

    if [[ -n "$NOTES_FILE" ]]; then
        replace_release_notes "$version" "$dry_run"
        return 0
    fi

    refresh_release_notes_if_stale "$version" verbose "$dry_run" \
        || { echo "Aborted."; return 0; }
}

# Replaces the committed release-notes/v<version>.md with --notes-file,
# for notes polished by hand or by a skill since `bump`.
# Args: <version> <dry_run_bool>
replace_release_notes() {
    local version="$1"
    local dry_run="$2"
    local notes_file="release-notes/v${version}.md"

    [[ -f "$notes_file" ]] \
        || die "no $notes_file yet — run 'bump' first."

    if cmp -s "$NOTES_FILE" "$notes_file"; then
        green "$notes_file already matches $NOTES_FILE."
        return 0
    fi

    echo ""
    blue "Diff (committed → $NOTES_FILE):"
    echo ""
    diff "$notes_file" "$NOTES_FILE" || true
    echo ""

    if $dry_run; then
        blue "Dry run complete — no changes made."
        return 0
    fi

    require_on_main "replacing the notes"

    confirm "Replace $notes_file with $NOTES_FILE? [y/N]" \
        || { echo "Aborted."; return 0; }

    cp "$NOTES_FILE" "$notes_file"
    git add "$notes_file"
    git commit -m "chore(release): refresh v${version} notes"
    git push origin main
    green "Replaced $notes_file and pushed to main."
}

# ── ship ────────────────────────────────────────────────────────────────────

cmd_ship() {
    local dry_run=false
    for arg in "$@"; do
        case "$arg" in
            --dry-run) dry_run=true ;;
            -h|--help) usage 0 ;;
            *)         usage ;;
        esac
    done

    require_clean_tree

    local version
    version=$(current_version)
    [[ -n "$version" ]] \
        || die "could not read MARKETING_VERSION from Version.xcconfig"

    local tag="v${version}"
    git fetch --tags --quiet origin 2>/dev/null || true

    if git rev-parse "$tag" &>/dev/null; then
        die "$tag already exists. If this version really hasn't shipped, delete the tag first; otherwise bump to a new version."
    fi

    local head_sha head_subject
    head_sha=$(git rev-parse --short HEAD)
    head_subject=$(git log -1 --pretty=%s)

    echo ""
    bold "Ship tag"
    echo "  Tag:    $tag"
    echo "  Commit: $head_sha — $head_subject"
    echo ""

    if $dry_run; then
        blue "Dry run complete — no tag created."
        return 0
    fi

    confirm "Mark $tag as shipped? [y/N]" \
        || { echo "Aborted."; return 0; }

    git tag -a "$tag" -m "Release $tag"
    git push origin "$tag"
    green "Pushed $tag. GitHub Release workflow will generate the public release."
}

# ── Dispatch ────────────────────────────────────────────────────────────────

[[ $# -ge 1 ]] || usage

cmd="$1"
shift

case "$cmd" in
    -h|--help|help) usage 0 ;;
esac

# Options for scripted runs, taken out before each subcommand sees its
# arguments. See the header for what they do.
ASSUME_YES=false
KEEP_NOTES=false
NOTES_FILE=""
args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --yes)        ASSUME_YES=true ;;
        --keep-notes) KEEP_NOTES=true ;;
        --notes-file)
            [[ $# -ge 2 ]] || die "--notes-file needs a path."
            NOTES_FILE="$2"
            shift
            ;;
        *)            args+=("$1") ;;
    esac
    shift
done

if [[ -n "$NOTES_FILE" ]]; then
    case "$cmd" in
        bump|refresh-notes) ;;
        *) die "--notes-file only works with bump and refresh-notes." ;;
    esac
    $KEEP_NOTES && die "--notes-file and --keep-notes don't go together."
    # Resolve it before load_app_config moves to the repository root.
    NOTES_FILE="$(cd "$(dirname "$NOTES_FILE")" && pwd)/$(basename "$NOTES_FILE")"
fi
if $KEEP_NOTES; then
    case "$cmd" in
        refresh-notes|archive) ;;
        *) die "--keep-notes only works with refresh-notes and archive." ;;
    esac
fi

load_app_config
[[ -z "$NOTES_FILE" ]] || check_notes_file

# Bash 3.2 treats "${args[@]}" on an empty array as unset under set -u.
set -- ${args[@]+"${args[@]}"}

case "$cmd" in
    bump)           cmd_bump "$@" ;;
    refresh-notes)  cmd_refresh_notes "$@" ;;
    check-schema)   cmd_check_schema "$@" ;;
    archive)        cmd_archive "$@" ;;
    internal)       cmd_internal "$@" ;;
    ship)           cmd_ship "$@" ;;
    *)              usage ;;
esac
