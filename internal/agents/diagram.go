package agents

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"image/png"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"aidlc/internal/workflow"
)

const diagramOutputLimit = 8 * 1024 * 1024

var errDiagramOutputTooLarge = errors.New("a imagem gerada excede o limite da prévia")

type diagramOutput struct{ buffer bytes.Buffer }

func (output *diagramOutput) Write(data []byte) (int, error) {
	if len(data) > diagramOutputLimit-output.buffer.Len() {
		return 0, errDiagramOutputTooLarge
	}
	return output.buffer.Write(data)
}

func RenderProjectDiagram(ctx context.Context, workspace, relative, expected string) (workflow.ProjectFile, error) {
	source, err := workflow.ReadProjectScene(workspace, relative)
	if err != nil {
		return workflow.ProjectFile{}, err
	}
	if expected != "" && expected != fmt.Sprintf("%x", sha256.Sum256(source.Data)) {
		return workflow.ProjectFile{}, errors.New("o diagrama mudou. Atualize o andamento e abra a revisão atual")
	}
	search := newSearchPath()
	executable := search.find("excalidraw")
	if executable == "" {
		return workflow.ProjectFile{}, errors.New("instale o CLI oficial do Excalidraw e um navegador compatível para gerar a prévia")
	}
	cache, err := os.UserCacheDir()
	if err != nil {
		return workflow.ProjectFile{}, err
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	env := slices.DeleteFunc(search.env(), func(entry string) bool {
		key, _, _ := strings.Cut(entry, "=")
		switch key {
		case "EXCALIDRAW_API_KEY", "EXCALIDRAW_NO_UPDATE_NOTIFIER", "EXCALIDRAW_FONTS_URL":
			return true
		}
		return false
	})
	env = append(env, "EXCALIDRAW_NO_UPDATE_NOTIFIER=1", "EXCALIDRAW_FONTS_URL=none")
	pngData, err := renderScene(ctx, executable, env, filepath.Join(cache, "AI DLC", "diagram-previews"), source.Data)
	if err != nil {
		return workflow.ProjectFile{}, err
	}
	return workflow.ProjectFile{Path: relative, MIMEType: "image/png", Data: pngData}, nil
}

func renderScene(ctx context.Context, executable string, env []string, cache string, scene []byte) ([]byte, error) {
	version := exec.CommandContext(ctx, executable, "--version")
	version.Env = env
	version.Dir = os.TempDir()
	version.WaitDelay = 250 * time.Millisecond
	revision, err := version.Output()
	if err != nil {
		return nil, fmt.Errorf("verificar versão do Excalidraw: %w", err)
	}
	cacheKey := sha256.New()
	fmt.Fprintf(cacheKey, "png/2048/v1\n%s\n%s\n", executable, revision)
	cacheKey.Write(scene)
	destination := filepath.Join(cache, fmt.Sprintf("%x.png", cacheKey.Sum(nil)))
	if file, err := os.Open(destination); err == nil {
		data, err := io.ReadAll(io.LimitReader(file, diagramOutputLimit+1))
		file.Close()
		if err == nil && validDiagramPNG(data) {
			return data, nil
		}
	}

	render := exec.CommandContext(ctx, executable, "render", "-", "--out", "-", "--format", "png",
		"--max-width", "2048", "--max-height", "2048", "--timeout", "12000", "--fonts-url", "none")
	render.Env = env
	render.Dir = os.TempDir()
	render.Stdin = bytes.NewReader(scene)
	render.WaitDelay = 250 * time.Millisecond
	var output diagramOutput
	render.Stdout = &output
	runErr := render.Run()
	data := output.buffer.Bytes()
	switch {
	case ctx.Err() != nil:
		return nil, errors.New("a prévia do Excalidraw excedeu o tempo disponível ou foi cancelada")
	case errors.Is(runErr, errDiagramOutputTooLarge):
		return nil, runErr
	case runErr != nil:
		return nil, fmt.Errorf("o Excalidraw não renderizou a cena; verifique a instalação e o navegador: %w", runErr)
	case !validDiagramPNG(data):
		return nil, errors.New("o Excalidraw retornou uma imagem inválida")
	}
	if os.MkdirAll(cache, 0o700) == nil {
		if file, err := os.CreateTemp(cache, "preview-*.png"); err == nil {
			defer os.Remove(file.Name())
			_, writeErr := file.Write(data)
			if closeErr := file.Close(); writeErr == nil && closeErr == nil {
				_ = os.Rename(file.Name(), destination)
			}
		}
	}
	return data, nil
}

func validDiagramPNG(data []byte) bool {
	if len(data) > diagramOutputLimit {
		return false
	}
	config, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil || config.Width > 2048 || config.Height > 2048 {
		return false
	}
	_, err = png.Decode(bytes.NewReader(data))
	return err == nil
}
