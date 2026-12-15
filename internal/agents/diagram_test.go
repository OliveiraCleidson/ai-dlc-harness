package agents

import (
	"bytes"
	"context"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestDiagramRendererCacheAndDeadline(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("fixture requires a POSIX shell")
	}
	fixture := t.TempDir()
	var data bytes.Buffer
	if err := png.Encode(&data, image.NewRGBA(image.Rect(0, 0, 20, 10))); err != nil {
		t.Fatal(err)
	}
	imagePath := filepath.Join(fixture, "preview.png")
	if err := os.WriteFile(imagePath, data.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	log := filepath.Join(fixture, "renders")
	command := filepath.Join(fixture, "excalidraw")
	writeCommand(t, fixture, "excalidraw", `
if [ "$1" = "--version" ]; then printf '1.4.0\n'; exit; fi
test "$*" = "render - --out - --format png --max-width 2048 --max-height 2048 --timeout 12000 --fonts-url none" || exit 2
input=$(/bin/cat)
if [ "$input" = "timeout" ]; then exec /bin/sleep 10; fi
if [ "$input" = "invalid" ]; then printf 'invalid png'; exit; fi
printf '%s\n' "$input" >> "$RENDER_LOG"
/bin/cat "$RENDER_IMAGE"
`)
	env := append(os.Environ(), "RENDER_LOG="+log, "RENDER_IMAGE="+imagePath)
	cache := filepath.Join(fixture, "cache")
	for _, source := range []string{"first", "first", "second"} {
		picture, err := renderScene(context.Background(), command, env, cache, []byte(source))
		if err != nil || !bytes.Equal(picture, data.Bytes()) {
			t.Fatalf("render %s: %v", source, err)
		}
	}
	if rendered, err := os.ReadFile(log); err != nil || string(rendered) != "first\nsecond\n" {
		t.Fatalf("the cache did not follow the scene: %q, %v", rendered, err)
	}
	if _, err := renderScene(context.Background(), command, env, cache, []byte("invalid")); err == nil {
		t.Fatal("accepted an invalid PNG")
	}
	if _, err := renderScene(context.Background(), filepath.Join(fixture, "missing"), env, cache, []byte("first")); err == nil {
		t.Fatal("accepted a missing renderer")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	if _, err := renderScene(ctx, command, env, cache, []byte("timeout")); err == nil || !strings.Contains(err.Error(), "tempo disponível") {
		t.Fatalf("expected the preview deadline, got %v", err)
	}
}
