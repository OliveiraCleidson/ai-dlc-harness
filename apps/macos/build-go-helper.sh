#!/bin/sh
set -eu

export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
if ! command -v go >/dev/null 2>&1; then
    echo 'error: Instale Go 1.27 ou mais recente para compilar o AIDLC.' >&2
    exit 1
fi

cd "$SRCROOT/../.."

work_dir="$TARGET_TEMP_DIR/aidlc-go"
executable_dir="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH"
mkdir -p "$work_dir" "$executable_dir"

set --
for arch in $ARCHS; do
    case "$arch" in
        arm64) go_arch=arm64 ;;
        x86_64) go_arch=amd64 ;;
        *) echo "error: Arquitetura macOS não suportada pelo build da CLI: $arch" >&2; exit 1 ;;
    esac
    binary="$work_dir/aidlc-$go_arch"
    flags="-X main.buildVersion=$MARKETING_VERSION+$CURRENT_PROJECT_VERSION"
    if [ "$CONFIGURATION" = Debug ]; then
        flags="$flags -X main.debugFixtures=1"
    fi
    GOOS=darwin GOARCH="$go_arch" CGO_ENABLED=0 go build -ldflags "$flags" -o "$binary" ./cmd/aidlc
    set -- "$@" "$binary"
done

helper="$work_dir/aidlc-cli"
if [ "$#" -eq 1 ]; then
    cp "$1" "$helper"
else
    xcrun lipo -create "$@" -output "$helper"
fi

codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$helper"
mv -f "$helper" "$executable_dir/aidlc-cli"
