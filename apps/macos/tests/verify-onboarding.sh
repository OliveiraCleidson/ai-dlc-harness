#!/bin/sh
set -eu

cd "$(dirname "$0")/../../.."
if [ "$#" -eq 0 ]; then
    set -- --onboarding --codex-fixture --workflow-fixture --agent-context --workspace-shell --workspace-restore --import-project --project-upgrade \
        --process-journey
fi
if [ "$1" = "--help" ]; then
    printf '%s\n' 'Usage: verify-onboarding.sh [--build-only | SCENARIO ...]' \
        'Scenarios: --onboarding --codex-fixture --workflow-fixture --agent-context --workspace-shell' \
        '           --workspace-restore --import-project --project-upgrade --process-journey --workflow-real --codex-real'
    exit 0
fi
failed=
for scenario do
    case "$scenario" in
        --onboarding|--codex-fixture|--workflow-fixture|--agent-context|--workspace-shell|--workspace-restore|--import-project|--project-upgrade|--process-journey|--workflow-real|--codex-real) ;;
        --build-only) [ "$#" -eq 1 ] || { echo '--build-only must be used alone.' >&2; exit 2; } ;;
        *) printf 'Unknown GUI scenario: %s\n' "$scenario" >&2; exit 2 ;;
    esac
done

test_root="$PWD/.build/onboarding-regression"
app="$test_root/xcode/Build/Products/Debug/AIDLC.app"
xcodebuild -project apps/macos/AIDLC.xcodeproj -scheme AIDLC -configuration Debug \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$test_root/xcode" \
    PRODUCT_BUNDLE_IDENTIFIER=dev.cleidsonoliveira.aidlc.onboarding-regression \
    INFOPLIST_KEY_CFBundleDisplayName="AI DLC Teste" ONLY_ACTIVE_ARCH=YES build -quiet
[ "$1" != "--build-only" ] || exit 0

fixtures=$(mktemp -d "${TMPDIR:-/tmp}/aidlc-gui-regression.XXXXXX")
trap 'rm -rf "$fixtures"' EXIT
swiftc apps/macos/tests/OnboardingRegression.swift -o "$fixtures/regression"

install_fixture() {
    source=$1
    target=$2
    if [ ! -x "$target" ]; then
        cp "apps/macos/tests/$source" "$target"
        chmod u+x "$target"
    fi
}

for scenario do
    case "$scenario" in
        --onboarding|--workflow-fixture|--codex-real)
            fixture_path="$fixtures/base"
            mkdir -p "$fixture_path"
            install_fixture kiro-fixture.py "$fixture_path/kiro-cli"
            install_fixture slow-acp-fixture.py "$fixture_path/agy"
            ;;
        --codex-fixture)
            fixture_path="$fixtures/codex"
            mkdir -p "$fixture_path"
            install_fixture codex-app-server-fixture.py "$fixture_path/codex"
            ;;
        --workflow-real) fixture_path=/usr/bin ;;
        *)
            fixture_path="$fixtures/context"
            mkdir -p "$fixture_path"
            install_fixture kiro-fixture.py "$fixture_path/kiro-cli"
            install_fixture codex-app-server-fixture.py "$fixture_path/codex"
            install_fixture excalidraw-fixture.py "$fixture_path/excalidraw"
            if [ ! -x "$fixture_path/agy" ]; then
                printf '#!/bin/sh\nexit 1\n' > "$fixture_path/agy"
                chmod u+x "$fixture_path/agy"
            fi
            ;;
    esac

    printf '\n==> GUI %s\n' "${scenario#--}"
    set -- "$app" "$fixture_path"
    if [ "$scenario" != "--onboarding" ]; then set -- "$@" "${scenario#--}"; fi
    /usr/bin/time -p "$fixtures/regression" "$@" || failed="$failed ${scenario#--}"
done

if [ -n "$failed" ]; then
    printf '\nFailed GUI scenarios:%s\n' "$failed" >&2
    exit 1
fi
