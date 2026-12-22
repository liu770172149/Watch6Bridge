package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"watchhomeass/gateway/internal/config"
)

func testConfig(t *testing.T) []byte {
	t.Helper()
	b, e := os.ReadFile("../../../fnos/app/config.default.yaml")
	if e != nil {
		t.Fatal(e)
	}
	return b
}
func TestStorageMigrationAndPointer(t *testing.T) {
	root := t.TempDir()
	etc := filepath.Join(root, "etc")
	data := filepath.Join(root, "data")
	if e := os.Mkdir(etc, 0700); e != nil {
		t.Fatal(e)
	}
	if e := os.Mkdir(data, 0700); e != nil {
		t.Fatal(e)
	}
	b := testConfig(t)
	if e := atomicPrivate(filepath.Join(etc, "config.yaml"), b); e != nil {
		t.Fatal(e)
	}
	// The managed path is the default migration destination; runtime DB and
	// pairing pepper already there must remain byte-identical.
	for _, name := range []string{"watch-gateway.db", "pair-pepper"} {
		if e := atomicPrivate(filepath.Join(data, name), []byte(name)); e != nil {
			t.Fatal(e)
		}
	}
	if e := prepareStorage(etc, data, "", "managed", ""); e != nil {
		t.Fatal(e)
	}
	pointer, e := os.ReadFile(filepath.Join(etc, "storage.path"))
	if e != nil || strings.TrimSpace(string(pointer)) != data {
		t.Fatalf("pointer: %q %v", pointer, e)
	}
	c, e := config.Load(filepath.Join(data, "config.yaml"))
	if e != nil {
		t.Fatal(e)
	}
	old, e := config.Parse(b)
	if e != nil || c.Hash() != old.Hash() {
		t.Fatal("migrated configuration differs")
	}
	for _, name := range []string{"watch-gateway.db", "pair-pepper"} {
		v, e := os.ReadFile(filepath.Join(data, name))
		if e != nil || string(v) != name {
			t.Fatal("persistent data changed")
		}
	}
	// A subsequent upgrade cannot change an already selected directory.
	if e := prepareStorage(etc, data, "", "custom", "/vol1/another"); e != nil {
		t.Fatal(e)
	}
	if _, e := os.Stat(filepath.Join(etc, "config.yaml")); e != nil {
		t.Fatal("legacy backup removed")
	}
}
func TestStorageFreshAndUnsafePath(t *testing.T) {
	root := t.TempDir()
	etc := filepath.Join(root, "etc")
	data := filepath.Join(root, "data")
	def := filepath.Join(root, "default")
	if e := os.Mkdir(etc, 0700); e != nil {
		t.Fatal(e)
	}
	if e := atomicPrivate(def, testConfig(t)); e != nil {
		t.Fatal(e)
	}
	for _, p := range []string{"/tmp", "/vol1", "/vol1/../tmp", "relative", "/vol1/a\nfoo"} {
		if _, e := customStorage(p); e == nil {
			t.Fatalf("allowed unsafe custom path %q", p)
		}
	}
	if e := prepareStorage(etc, data, def, "managed", ""); e != nil {
		t.Fatal(e)
	}
	st, e := os.Stat(filepath.Join(data, "config.yaml"))
	if e != nil || st.Mode().Perm() != 0600 {
		t.Fatal("configuration not private")
	}
}

func TestStorageCustomMigration(t *testing.T) {
	root, e := os.MkdirTemp("", "w6-")
	if e != nil {
		t.Fatal(e)
	}
	defer os.RemoveAll(root)
	// Only adapt the volume root to the unprivileged CI temporary directory.
	previous := volumePath
	volumePath = regexp.MustCompile("^" + regexp.QuoteMeta(root) + "/.+$")
	defer func() { volumePath = previous }()
	etc := filepath.Join(root, "etc")
	data := filepath.Join(root, "legacy")
	parent := filepath.Join(root, "user-storage")
	for _, p := range []string{etc, data, parent} {
		if e := os.Mkdir(p, 0700); e != nil {
			t.Fatal(e)
		}
	}
	raw, e := os.ReadFile("../../config.yaml.example")
	if e != nil {
		t.Fatal(e)
	}
	if e = atomicPrivate(filepath.Join(etc, "config.yaml"), raw); e != nil {
		t.Fatal(e)
	}
	if e = atomicPrivate(filepath.Join(etc, "ha-token"), []byte("fixture-token")); e != nil {
		t.Fatal(e)
	}
	for _, name := range []string{"watch-gateway.db", "pair-pepper", "watch-gateway.db-wal"} {
		if e = atomicPrivate(filepath.Join(data, name), []byte(name)); e != nil {
			t.Fatal(e)
		}
	}
	if e = prepareStorage(etc, data, "", "custom", parent); e != nil {
		t.Fatal(e)
	}
	dest := filepath.Join(parent, "Watch6Gateway")
	for _, name := range []string{"watch-gateway.db", "pair-pepper", "watch-gateway.db-wal", "config.yaml", "ha-token"} {
		if _, e = readPrivate(filepath.Join(dest, name), config.MaxConfigBytes); e != nil {
			t.Fatalf("missing %s: %v", name, e)
		}
	}
	if e = prepareStorage(etc, data, "", "managed", ""); e != nil {
		t.Fatal(e)
	}
	b, e := os.ReadFile(filepath.Join(etc, "storage.path"))
	if e != nil || strings.TrimSpace(string(b)) != dest {
		t.Fatal("custom directory not retained")
	}
	if _, e = readPrivate(filepath.Join(data, "watch-gateway.db"), 128); e != nil {
		t.Fatal("legacy database deleted")
	}
}
