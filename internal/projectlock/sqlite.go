package projectlock

import (
	"context"
	"database/sql"
	"errors"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	_ "modernc.org/sqlite"
)

func OpenDatabase(root, filename string) (*sql.DB, error) {
	folder := filepath.Join(root, ".aidlc-interface")
	if err := os.Mkdir(folder, 0o700); err != nil && !errors.Is(err, fs.ErrExist) {
		return nil, err
	}
	if info, err := os.Lstat(folder); err != nil || !info.IsDir() {
		return nil, errors.New("a pasta de controle do AI-DLC precisa ser local ao projeto")
	}
	for _, suffix := range []string{"", "-journal", "-wal", "-shm"} {
		info, err := os.Lstat(filepath.Join(folder, filename+suffix))
		if err == nil && !info.Mode().IsRegular() || err != nil && !errors.Is(err, fs.ErrNotExist) {
			return nil, errors.New("o arquivo de controle do AI-DLC não pode ser aberto")
		}
	}
	databasePath := filepath.ToSlash(filepath.Join(folder, filename))
	if !strings.HasPrefix(databasePath, "/") {
		databasePath = "/" + databasePath
	}
	query := "_pragma=busy_timeout(1200)&_txlock=immediate"
	if strings.HasPrefix(filename, "review-") {
		query = "_pragma=busy_timeout(25)&_txlock=immediate"
	}
	location := url.URL{Scheme: "file", Path: databasePath, RawQuery: query}
	db, err := sql.Open("sqlite", location.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	return db, nil
}

func Acquire(ctx context.Context, root string) (func(), error) {
	db, err := OpenDatabase(root, "turn.sqlite3")
	if err != nil {
		return nil, err
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		db.Close()
		return nil, errors.New("há outro turno AI-DLC em andamento neste projeto")
	}
	return func() { _ = tx.Rollback(); _ = db.Close() }, nil
}

// OpenDatabaseReadOnly opens an existing project database without creating
// files or taking write locks. It returns fs.ErrNotExist when there is none.
func OpenDatabaseReadOnly(root, filename string) (*sql.DB, error) {
	databasePath := filepath.Join(root, ".aidlc-interface", filename)
	info, err := os.Lstat(databasePath)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("o arquivo de controle do AI-DLC não pode ser aberto")
	}
	databasePath = filepath.ToSlash(databasePath)
	if !strings.HasPrefix(databasePath, "/") {
		databasePath = "/" + databasePath
	}
	location := url.URL{Scheme: "file", Path: databasePath, RawQuery: "mode=ro&_pragma=busy_timeout(200)"}
	db, err := sql.Open("sqlite", location.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	return db, nil
}
