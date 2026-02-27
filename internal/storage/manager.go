package storage

import (
	"fmt"
	"io"
	"mime/multipart"
	"os"
	"path/filepath"
)

type Manager struct {
	baseDir string
}

type FileInfo struct {
	Name string `json:"name"`
	Size int64  `json:"size"`
	Type string `json:"type"` // e.g. "iso", "qcow2"
}

func NewManager(baseDir string) (*Manager, error) {
	if err := os.MkdirAll(baseDir, 0755); err != nil {
		return nil, fmt.Errorf("failed to create storage dir: %w", err)
	}
	return &Manager{baseDir: baseDir}, nil
}

func (m *Manager) ListFiles() ([]FileInfo, error) {
	entries, err := os.ReadDir(m.baseDir)
	if err != nil {
		return nil, fmt.Errorf("failed to read storage dir: %w", err)
	}

	var files []FileInfo
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			continue
		}
		
		ext := filepath.Ext(info.Name())
		fType := "unknown"
		if ext == ".iso" {
			fType = "iso"
		} else if ext == ".qcow2" || ext == ".img" {
			fType = "disk"
		}

		files = append(files, FileInfo{
			Name: info.Name(),
			Size: info.Size(),
			Type: fType,
		})
	}
	return files, nil
}

func (m *Manager) SaveUpload(file multipart.File, header *multipart.FileHeader) error {
	// Sanitize filename
	fileName := filepath.Base(header.Filename)
	outPath := filepath.Join(m.baseDir, fileName)

	out, err := os.Create(outPath)
	if err != nil {
		return fmt.Errorf("failed to create file on disk: %w", err)
	}
	defer out.Close()

	if _, err := io.Copy(out, file); err != nil {
		return fmt.Errorf("failed to save file: %w", err)
	}

	return nil
}

func (m *Manager) DeleteFile(name string) error {
	// Basic sanitization
	safeName := filepath.Base(name)
	return os.Remove(filepath.Join(m.baseDir, safeName))
}
