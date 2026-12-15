package agents

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

const maxImageBytes = 8 * 1024 * 1024

type chatArtifact struct {
	ID       string `json:"id"`
	Path     string `json:"path"`
	MimeType string `json:"mimeType"`
}

type imageContent struct {
	Data string
	URI  string
}

func (connection *acpConnection) storeImage(source imageContent) (chatArtifact, error) {
	if source.URI != "" {
		if data, err := connection.readImageFile(source.URI); err == nil {
			if artifact, err := connection.persistImage(data); err == nil {
				return artifact, nil
			}
		}
	}
	if source.Data == "" {
		return chatArtifact{}, errors.New("o arquivo gerado não está disponível para visualização")
	}
	encoded := source.Data
	if strings.HasPrefix(encoded, "data:image/") {
		prefix, payload, ok := strings.Cut(encoded, ",")
		if !ok || !strings.HasSuffix(prefix, ";base64") {
			return chatArtifact{}, errors.New("formato de imagem recebido inválido")
		}
		encoded = payload
	}
	if len(encoded) > base64.StdEncoding.EncodedLen(maxImageBytes) {
		return chatArtifact{}, errors.New("a imagem gerada excede 8 MiB")
	}
	data, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return chatArtifact{}, errors.New("dados da imagem inválidos")
	}
	return connection.persistImage(data)
}

func (connection *acpConnection) readImageFile(reference string) ([]byte, error) {
	file := reference
	workspace := connection.artifactWorkspace
	if workspace == "" && !connection.native && connection.command != nil {
		workspace = connection.command.Dir
	}
	if strings.HasPrefix(reference, "file:") {
		parsed, err := url.Parse(reference)
		if err != nil || parsed.Host != "" || parsed.RawQuery != "" || parsed.Fragment != "" {
			return nil, errors.New("referência de imagem inválida")
		}
		file = parsed.Path
	}
	if !filepath.IsAbs(file) {
		if strings.Contains(file, "://") || workspace == "" {
			return nil, errors.New("a imagem apontou para um endereço remoto")
		}
		file = filepath.Join(workspace, file)
	}
	file, err := filepath.EvalSymlinks(file)
	if err != nil {
		return nil, err
	}
	codexHome := os.Getenv("CODEX_HOME")
	if codexHome == "" {
		if home, err := os.UserHomeDir(); err == nil {
			codexHome = filepath.Join(home, ".codex")
		}
	}
	var roots []string
	if workspace != "" {
		roots = append(roots, workspace)
	}
	if codexHome != "" {
		roots = append(roots, filepath.Join(codexHome, "generated_images"))
	}
	for _, permitted := range roots {
		rootPath, err := filepath.EvalSymlinks(permitted)
		if err != nil {
			continue
		}
		relative, err := filepath.Rel(rootPath, file)
		if err != nil || !filepath.IsLocal(relative) {
			continue
		}
		root, err := os.OpenRoot(rootPath)
		if err != nil {
			return nil, err
		}
		defer root.Close()
		info, err := root.Stat(relative)
		if err != nil {
			return nil, err
		}
		if !info.Mode().IsRegular() || info.Size() > maxImageBytes {
			return nil, errors.New("arquivo de imagem inválido ou acima de 8 MiB")
		}
		handle, err := root.Open(relative)
		if err != nil {
			return nil, err
		}
		defer handle.Close()
		return io.ReadAll(io.LimitReader(handle, maxImageBytes+1))
	}
	return nil, errors.New("o arquivo de imagem está fora da sessão ou da pasta de imagens geradas")
}

func (connection *acpConnection) persistImage(data []byte) (chatArtifact, error) {
	if len(data) > maxImageBytes {
		return chatArtifact{}, errors.New("a imagem gerada excede 8 MiB")
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > 8000 || cfg.Height > 8000 ||
		int64(cfg.Width)*int64(cfg.Height) > 16_000_000 {
		return chatArtifact{}, errors.New("a imagem gerada tem formato ou dimensões inválidas")
	}
	if _, _, err := image.Decode(bytes.NewReader(data)); err != nil {
		return chatArtifact{}, errors.New("os dados da imagem gerada estão incompletos ou inválidos")
	}
	if connection.artifactDir == "" {
		config, err := os.UserConfigDir()
		if err != nil {
			return chatArtifact{}, err
		}
		connection.artifactDir = filepath.Join(config, "AI DLC", "artifacts")
	}
	if err := os.MkdirAll(connection.artifactDir, 0o700); err != nil {
		return chatArtifact{}, err
	}
	identifier := fmt.Sprintf("%x", sha256.Sum256(data))
	artifact := chatArtifact{ID: identifier, Path: filepath.Join(connection.artifactDir, identifier+"."+format), MimeType: "image/" + format}
	if info, err := os.Lstat(artifact.Path); err == nil && info.Mode().IsRegular() && info.Size() == int64(len(data)) {
		if existing, err := os.ReadFile(artifact.Path); err == nil && bytes.Equal(existing, data) {
			return artifact, nil
		}
	}
	temp, err := os.CreateTemp(connection.artifactDir, ".artifact-")
	if err != nil {
		return chatArtifact{}, err
	}
	defer os.Remove(temp.Name())
	_, err = temp.Write(data)
	if closeErr := temp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(temp.Name(), artifact.Path)
	}
	return artifact, err
}
