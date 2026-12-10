package store

import (
	"os"
	"path/filepath"
	"testing"
)

func TestBackupFile(t *testing.T) {
	dir := t.TempDir()
	s := &Store{Backups: dir}
	good := "20261125_120000_before-save.plist"
	if err := os.WriteFile(filepath.Join(dir, good), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if p, err := s.BackupFile(good); err != nil || p != filepath.Join(dir, good) {
		t.Fatalf("good name: %q %v", p, err)
	}
	for _, bad := range []string{
		"missing.plist",
		"../settings.json",
		"../../etc/passwd.plist",
		"sub/" + good,
		".hidden.plist",
		"notes.txt",
		"",
	} {
		if _, err := s.BackupFile(bad); err == nil {
			t.Errorf("%q should be refused", bad)
		}
	}
}

func TestPruneBackupsKeepsOtherLabels(t *testing.T) {
	dir := t.TempDir()
	s := &Store{Backups: dir}
	names := []string{
		"20261201_100000_before-autosave.plist",
		"20261201_100100_before-autosave.plist",
		"20261201_100200_before-autosave.plist",
		"20261201_090000_before-save.plist",
		"20261201_080000_before-restore.plist",
	}
	for _, n := range names {
		if err := os.WriteFile(filepath.Join(dir, n), []byte("x"), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	s.PruneBackups(AutosaveLabel, 2)
	for i, n := range names {
		_, err := os.Stat(filepath.Join(dir, n))
		if gone := os.IsNotExist(err); gone != (i == 0) {
			t.Errorf("%s: removed=%v", n, gone)
		}
	}
}
