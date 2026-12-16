#!/bin/sh
set -eu

cd "$(dirname "$0")/../../.."
test_root="$(pwd)/.build/onboarding-regression"
app="$test_root/xcode/Build/Products/Debug/AIDLC.app"
mkdir -p "$test_root/bin"
cp apps/macos/tests/kiro-fixture.py "$test_root/bin/kiro-cli"
cp apps/macos/tests/slow-acp-fixture.py "$test_root/bin/agy"
chmod u+x "$test_root/bin/kiro-cli" "$test_root/bin/agy"
mkdir -p "$test_root/codex-bin"
cp apps/macos/tests/codex-app-server-fixture.py "$test_root/codex-bin/codex"
chmod u+x "$test_root/codex-bin/codex"
mkdir -p "$test_root/context-bin"
cp "$test_root/bin/kiro-cli" "$test_root/codex-bin/codex" "$test_root/context-bin/"
cp apps/macos/tests/excalidraw-fixture.py "$test_root/context-bin/excalidraw"
printf '#!/bin/sh\nexit 1\n' > "$test_root/context-bin/agy"
chmod u+x "$test_root/context-bin/agy" "$test_root/context-bin/excalidraw"

swiftc apps/macos/AIDLC/Conversations/ChatTranscript.swift apps/macos/AIDLC/Conversations/ChatMarkdown.swift \
    apps/macos/AIDLC/Conversations/ComposerPolicy.swift \
    apps/macos/AIDLC/Artifacts/ProjectDocumentLink.swift apps/macos/AIDLC/Artifacts/ProjectDocumentLinkFilesystem.swift \
    apps/macos/AIDLC/Conversations/ChatHistoryStore.swift apps/macos/tests/ChatTranscriptRegression.swift -o "$test_root/chat-transcript-regression"
"$test_root/chat-transcript-regression"

swiftc -swift-version 6 apps/macos/AIDLC/Conversations/ConversationRecovery.swift \
    apps/macos/AIDLC/Conversations/ComposerPolicy.swift \
    apps/macos/AIDLC/Artifacts/ProjectDocumentLink.swift apps/macos/tests/ArchitectureCoreRegression.swift \
    -o "$test_root/architecture-core-regression"
"$test_root/architecture-core-regression"

swiftc -swift-version 6 apps/macos/AIDLC/Onboarding/JourneyState.swift apps/macos/AIDLC/Conversations/ConversationIdentity.swift \
    apps/macos/AIDLC/Conversations/ComposerPolicy.swift \
    apps/macos/AIDLC/Conversations/ConversationRecovery.swift \
    apps/macos/AIDLC/Conversations/ConversationViewModel.swift apps/macos/AIDLC/Conversations/ConversationTransport.swift apps/macos/AIDLC/Conversations/ConversationMetadata.swift \
    apps/macos/AIDLC/App/AIDLCHelper.swift apps/macos/AIDLC/Onboarding/AgentSetupService.swift \
    apps/macos/AIDLC/Conversations/ChatHistoryStore.swift apps/macos/AIDLC/Conversations/ChatTranscript.swift \
    apps/macos/tests/ConversationRegression.swift -o "$test_root/conversation-regression"
"$test_root/conversation-regression"

xcodebuild -project apps/macos/AIDLC.xcodeproj -scheme AIDLC -configuration Debug \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$test_root/xcode" \
    PRODUCT_BUNDLE_IDENTIFIER=dev.cleidsonoliveira.aidlc.onboarding-regression \
    INFOPLIST_KEY_CFBundleDisplayName="AI DLC Teste" ONLY_ACTIVE_ARCH=YES build -quiet
case "${1:-}" in
    --import-project) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" import-project ;;
    --workspace-shell) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" workspace-shell ;;
    --workspace-restore) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" workspace-restore ;;
    --agent-context) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" agent-context ;;
    --workflow-fixture) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/bin" workflow-fixture ;;
    --workflow-real) swift apps/macos/tests/OnboardingRegression.swift "$app" "/usr/bin" workflow-real ;;
    --codex-fixture) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/codex-bin" codex-fixture ;;
    --codex-real) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/bin" codex-real ;;
    *) swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/bin"
       swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/codex-bin" codex-fixture
       swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/bin" workflow-fixture
       swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" agent-context
       swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" workspace-shell
       swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" workspace-restore
       swift apps/macos/tests/OnboardingRegression.swift "$app" "$test_root/context-bin" import-project ;;
esac
