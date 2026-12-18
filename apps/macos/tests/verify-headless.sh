#!/bin/sh
set -eu

cd "$(dirname "$0")/../../.."
if [ "$#" -eq 0 ]; then
    set -- policies process diagrams transcript documents storage conversation presentation-core
fi

policies=false
process=false
diagrams=false
conversation=false
presentation_core=false
transcript_groups=
for suite do
    case "$suite" in
        policies) policies=true ;;
        process) process=true ;;
        diagrams) diagrams=true ;;
        transcript|documents|storage) transcript_groups="$transcript_groups $suite" ;;
        conversation) conversation=true ;;
        presentation-core) presentation_core=true ;;
        *) printf 'Unknown headless suite: %s\n' "$suite" >&2; exit 2 ;;
    esac
done

test_root=$(mktemp -d "${TMPDIR:-/tmp}/aidlc-swift-regression.XXXXXX")
trap 'rm -rf "$test_root"' EXIT

if "$policies"; then
    swiftc -swift-version 6 apps/macos/AIDLC/Conversations/ConversationRecovery.swift \
        apps/macos/AIDLC/Conversations/ComposerPolicy.swift \
        apps/macos/AIDLC/Artifacts/ProjectDocumentLink.swift apps/macos/AIDLC/Workflow/WorkflowGateCatalog.swift \
        apps/macos/tests/WorkflowGateRegression.swift apps/macos/tests/ArchitectureCoreRegression.swift \
        -o "$test_root/policies"
    "$test_root/policies"
fi

if "$process"; then
    swiftc -swift-version 6 apps/macos/AIDLC/Process/ProcessMode.swift apps/macos/AIDLC/Process/ProcessOverview.swift \
        apps/macos/AIDLC/Process/ProcessOverviewModel.swift apps/macos/AIDLC/Process/PreparationOutline.swift \
        apps/macos/AIDLC/Process/ProcessMap.swift apps/macos/AIDLC/Process/ProcessTimeline.swift \
        apps/macos/AIDLC/Process/ProcessReviewLens.swift apps/macos/AIDLC/Process/ProcessDependencies.swift \
        apps/macos/AIDLC/Process/ProcessBoard.swift apps/macos/AIDLC/Process/ReviewComments.swift \
        apps/macos/AIDLC/Process/ReviewCommentsModel.swift \
        apps/macos/tests/ProcessRegression.swift -o "$test_root/process"
    "$test_root/process"
fi

if "$diagrams"; then
    swiftc -swift-version 6 apps/macos/AIDLC/Conversations/Presentation/MermaidDiagram.swift \
        apps/macos/AIDLC/Conversations/Presentation/ChatMarkdownView.swift apps/macos/AIDLC/Conversations/ChatMarkdown.swift \
        apps/macos/AIDLC/Artifacts/ProjectDocumentLink.swift apps/macos/AIDLC/App/AppTypography.swift \
        apps/macos/tests/MermaidRegression.swift -o "$test_root/diagrams"
    "$test_root/diagrams" apps/macos/AIDLC/Resources/Mermaid/mermaid.min.js
fi

if [ -n "$transcript_groups" ]; then
    swiftc -swift-version 6 apps/macos/AIDLC/Conversations/ChatTranscript.swift apps/macos/AIDLC/Conversations/ChatMarkdown.swift \
        apps/macos/AIDLC/Conversations/ComposerPolicy.swift \
        apps/macos/AIDLC/Artifacts/ProjectDocumentLink.swift apps/macos/AIDLC/Artifacts/ProjectDocumentLinkFilesystem.swift \
        apps/macos/AIDLC/Conversations/ChatQuestions.swift apps/macos/AIDLC/Conversations/ChatHistoryStore.swift apps/macos/tests/ChatTranscriptRegression.swift \
        -o "$test_root/transcript"
    # The group names above are a fixed set of single words.
    "$test_root/transcript" $transcript_groups
fi

if "$conversation"; then
    swiftc -swift-version 6 apps/macos/AIDLC/Onboarding/JourneyState.swift apps/macos/AIDLC/Conversations/ConversationIdentity.swift \
        apps/macos/AIDLC/Conversations/ComposerPolicy.swift apps/macos/AIDLC/Conversations/ConversationRecovery.swift \
        apps/macos/AIDLC/Conversations/ConversationViewModel.swift apps/macos/AIDLC/Conversations/ConversationTransport.swift \
        apps/macos/AIDLC/Conversations/ConversationDiagnostics.swift \
        apps/macos/AIDLC/Conversations/ConversationMetadata.swift apps/macos/AIDLC/App/AIDLCHelper.swift \
        apps/macos/AIDLC/Onboarding/AgentSetupService.swift apps/macos/AIDLC/Conversations/ChatQuestions.swift apps/macos/AIDLC/Conversations/ChatHistoryStore.swift \
        apps/macos/AIDLC/Conversations/ChatTranscript.swift apps/macos/tests/Presentation/TransportFixture.swift apps/macos/tests/ConversationRegression.swift \
        apps/macos/tests/Contracts/ChatContractRegression.swift apps/macos/tests/Contracts/ConversationHistoryRegression.swift \
        -o "${AIDLC_CONTRACT_EXECUTABLE:-$test_root/conversation}"
    if [ -z "${AIDLC_CONTRACT_EXECUTABLE:-}" ]; then
        "$test_root/conversation"
    fi
fi

if "$presentation_core"; then
    swiftc -swift-version 6 apps/macos/AIDLC/Conversations/ChatMarkdown.swift \
        apps/macos/AIDLC/Artifacts/ProjectDocumentLink.swift \
        apps/macos/tests/Presentation/PresentationScenarios.swift \
        apps/macos/tests/Presentation/PresentationCoreRegression.swift -o "$test_root/presentation-core"
    "$test_root/presentation-core"
fi
