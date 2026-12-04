#!/bin/bash
set -e

if [ -z "$CI_BUILD_NUMBER" ]; then exit 0; fi
cd "$CI_PRIMARY_REPOSITORY_PATH"

# Build number — Xcode Cloud assigns a unique CI_BUILD_NUMBER per run.
echo "CURRENT_PROJECT_VERSION = $CI_BUILD_NUMBER" >> Version.xcconfig
echo "Set CURRENT_PROJECT_VERSION to $CI_BUILD_NUMBER"

# Provisional MARKETING_VERSION bump for closed trains.
#
# Apple closes a marketing-version train to new submissions once a build
# from that train is approved. Between 'release.sh ship' and
# the next deliberate 'release.sh bump', Version.xcconfig
# still holds the just-shipped version, so internal-TestFlight uploads
# from main commits would be rejected with ITMS-90186.
#
# To keep the main → internal TestFlight pipeline alive without forcing
# a premature semver decision, we override MARKETING_VERSION to the
# next patch number for THIS BUILD ONLY. xcconfig assignments are
# last-wins, so appending here overrides the literal at the top of the
# file. Nothing is committed back to git.
#
# Archive builds (build/X.Y.Z-N tags) skip this — those are deliberate
# submissions, and a closed train there should fail loudly so the user
# fixes it at the source (run `bump` before `archive`). Internal builds
# (internal/<date>.<n> tags, from `release.sh internal`) are dogfood like
# main-commit builds, so they get the provisional version too.
#
# Note: release.sh's `current_version` reads the *first* MARKETING_VERSION
# line, so this CI-only override is invisible to the script.
#
# Xcode Cloud's clone is shallow and does NOT fetch tags by default, so
# we must explicitly fetch v-tags before checking for a closed train.
# Without this fetch the rev-parse below silently returns non-zero and
# the bump never fires — exactly the failure mode that produced the
# original ITMS-90186 rejection on the first attempt at this fix.
if [ -z "$CI_TAG" ] || [[ "$CI_TAG" == internal/* ]]; then
    MARKETING_VERSION=$(grep '^MARKETING_VERSION' Version.xcconfig | head -1 | awk -F= '{print $2}' | tr -d ' ')
    echo "Checking whether train v$MARKETING_VERSION has shipped..."

    git fetch --tags --quiet origin 2>/dev/null || true

    if git rev-parse -q --verify "refs/tags/v$MARKETING_VERSION" >/dev/null 2>&1; then
        NEXT=$(awk -F. -v OFS=. '{$NF = $NF + 1; print}' <<< "$MARKETING_VERSION")
        echo "MARKETING_VERSION = $NEXT" >> Version.xcconfig
        echo ""
        echo "=========================================================="
        echo "  PROVISIONAL VERSION (not a semver decision)"
        echo "=========================================================="
        echo "  Train v$MARKETING_VERSION has shipped (v-tag exists)."
        echo "  Apple closes shipped trains to new uploads, so this"
        echo "  internal build uses $NEXT as a placeholder."
        echo ""
        echo "  Version.xcconfig on main is unchanged — still $MARKETING_VERSION."
        echo "  The next deliberate 'release.sh bump' picks the"
        echo "  real next version (could be patch / minor / major)."
        echo "=========================================================="
        echo ""
    else
        echo "Train v$MARKETING_VERSION is open (no v-tag); building as $MARKETING_VERSION."
    fi
fi
