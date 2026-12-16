package agents

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"image"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"os"
	"path/filepath"
	"regexp"
)

const maxInputImageSize = 2 * 1024 * 1024

var composerImageID = regexp.MustCompile(`^[A-Z2-7]{26}\.(png|jpg)$`)

type ComposerImage struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Bytes int    `json:"bytes"`
	Path  string `json:"path"`
}

func composerImageDirectory() (string, error) {
	config, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(config, "AI DLC", "composer-images"), nil
}

func StageComposerImage(path string) (ComposerImage, error) {
	directory, err := composerImageDirectory()
	if err != nil {
		return ComposerImage{}, err
	}
	return stageComposerImage(path, directory)
}

func stageComposerImage(path, directory string) (ComposerImage, error) {
	var result ComposerImage
	file, err := os.Open(path)
	if err != nil {
		return result, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxInputImageSize {
		return result, errors.New("escolha uma imagem PNG ou JPEG de até 2 MiB")
	}
	data, err := io.ReadAll(io.LimitReader(file, maxInputImageSize+1))
	if err != nil {
		return result, err
	}
	ext, _, err := validateComposerImage(data)
	if err != nil {
		return result, err
	}
	if _, _, err := image.Decode(bytes.NewReader(data)); err != nil {
		return result, errors.New("não foi possível ler a imagem anexada")
	}
	if err = os.MkdirAll(directory, 0o700); err != nil {
		return result, err
	}
	id := rand.Text() + ext
	destination := filepath.Join(directory, id)
	if err = os.WriteFile(destination, data, 0o600); err != nil {
		return result, err
	}
	return ComposerImage{ID: id, Name: filepath.Base(path), Bytes: len(data), Path: destination}, nil
}

func validateComposerImage(data []byte) (string, string, error) {
	if len(data) == 0 || len(data) > maxInputImageSize {
		return "", "", errors.New("a imagem precisa ter até 2 MiB")
	}
	info, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || info.Width <= 0 || info.Height <= 0 || info.Width > 4096 || info.Height > 4096 {
		return "", "", errors.New("use uma imagem PNG ou JPEG válida com até 4096 pixels por lado")
	}
	if format == "png" {
		return ".png", "image/png", nil
	}
	if format == "jpeg" {
		return ".jpg", "image/jpeg", nil
	}
	return "", "", errors.New("formato de imagem indisponível")
}

func composerImageInputs(ids []string, native bool) ([]map[string]string, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	if len(ids) > 3 {
		return nil, errors.New("anexe até três imagens por mensagem")
	}
	directory, err := composerImageDirectory()
	if err != nil {
		return nil, err
	}
	return composerImageInputsAt(directory, ids, native)
}

func composerImageInputsAt(directory string, ids []string, native bool) ([]map[string]string, error) {
	root, err := os.OpenRoot(directory)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	inputs := make([]map[string]string, 0, len(ids))
	for _, id := range ids {
		if !composerImageID.MatchString(id) {
			return nil, errors.New("identificador de imagem inválido")
		}
		info, err := root.Lstat(id)
		if err != nil || !info.Mode().IsRegular() || info.Size() > maxInputImageSize {
			return nil, errors.New("a imagem anexada não está disponível")
		}
		file, err := root.Open(id)
		if err != nil {
			return nil, err
		}
		data, err := io.ReadAll(io.LimitReader(file, maxInputImageSize+1))
		file.Close()
		if err != nil {
			return nil, err
		}
		ext, media, err := validateComposerImage(data)
		if err != nil || filepath.Ext(id) != ext {
			return nil, errors.New("a imagem anexada é inválida")
		}
		if native {
			inputs = append(inputs, map[string]string{"type": "localImage", "path": filepath.Join(directory, id)})
		} else {
			inputs = append(inputs, map[string]string{"type": "image", "mimeType": media, "data": base64.StdEncoding.EncodeToString(data)})
		}
	}
	return inputs, nil
}
