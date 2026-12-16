package workflow

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestChatArtifactPreviewIsBoundedProjectText(t *testing.T) {
	workspace := t.TempDir()
	artifact := filepath.Join(workspace, "mock.html")
	html := "<script>synthetic()</script>"
	if err := os.WriteFile(artifact, []byte(html), 0600); err != nil {
		t.Fatal(err)
	}
	file, err := PreviewProjectText(workspace, "mock.html")
	if err != nil || file.MIMEType != "text/plain; charset=utf-8" || string(file.Data) != html {
		t.Fatalf("expected inert preview: %+v %v", file, err)
	}
	if err := os.Symlink(artifact, filepath.Join(workspace, "symlink.html")); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(workspace, "large.md"), []byte(strings.Repeat("x", 16*1024+1)), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(artifact); err != nil {
		t.Fatal(err)
	}
	for _, inaccessible := range []string{"mock.html", "symlink.html", "large.md", "../outside.html", "other.pdf"} {
		if _, err := PreviewProjectText(workspace, inaccessible); err == nil {
			t.Fatalf("allowed inaccessible preview %q", inaccessible)
		}
	}
}
