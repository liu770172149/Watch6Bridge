package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"

	"watchhomeass/gateway/internal/config"
)

var volumePath = regexp.MustCompile(`^/vol[1-9][0-9]*/[^\r\n]+$`)

// Atomic replacement also flushes the parent directory (not just the file).
func atomicPrivate(path string, data []byte) error {
	f, e := os.CreateTemp(filepath.Dir(path), ".write-*")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	if _, e = f.Write(data); e == nil {
		e = f.Sync()
	}
	if ce := f.Close(); e == nil {
		e = ce
	}
	if e != nil {
		return e
	}
	if e = os.Rename(f.Name(), path); e != nil {
		return e
	}
	d, e := os.Open(filepath.Dir(path))
	if e != nil {
		return e
	}
	defer d.Close()
	return d.Sync()
}
func privateDir(path string) error {
	if e := os.MkdirAll(path, 0700); e != nil {
		return e
	}
	st, e := os.Lstat(path)
	if e != nil || !st.IsDir() || st.Mode().Perm() != 0700 {
		return errors.New("storage directory must be a private 0700 directory")
	}
	if st.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) {
		return errors.New("storage directory must belong to the package user")
	}
	return nil
}
func customStorage(parent string) (string, error) {
	if !volumePath.MatchString(parent) || filepath.Clean(parent) != parent {
		return "", errors.New("custom storage requires an existing /volN/... parent")
	}
	resolved, e := filepath.EvalSymlinks(parent)
	if e != nil || resolved != parent {
		return "", errors.New("custom storage parent must exist without symlinks")
	}
	st, e := os.Stat(parent)
	if e != nil || !st.IsDir() {
		return "", errors.New("custom storage parent not found")
	}
	dest := filepath.Join(parent, "Watch6Gateway")
	if len(filepath.Join(dest, "admin.sock")) > 100 {
		return "", errors.New("storage path is too long")
	}
	if e = privateDir(dest); e != nil {
		return "", e
	}
	return dest, nil
}
func readPrivate(path string, max int64) ([]byte, error) {
	f, e := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	st, e := f.Stat()
	if e != nil || !st.Mode().IsRegular() || st.Mode().Perm()&0077 != 0 || st.Size() > max {
		return nil, errors.New("invalid private file")
	}
	b, e := io.ReadAll(io.LimitReader(f, max+1))
	if e != nil || int64(len(b)) > max {
		return nil, errors.New("private file read failed")
	}
	return b, nil
}
func copyPrivate(src, dst string, max int64) error {
	if src == dst {
		return nil
	}
	b, e := readPrivate(src, max)
	if e != nil {
		return e
	}
	if _, e = os.Lstat(dst); !errors.Is(e, os.ErrNotExist) {
		if e != nil {
			return e
		}
		existing, e := readPrivate(dst, max)
		if e == nil && bytes.Equal(existing, b) {
			return nil
		}
		return errors.New("destination already contains different data")
	}
	return atomicPrivate(dst, b)
}

// Only invoked during installation or a stopped-service upgrade. Keep the old
// directory intact; publish the pointer only after copying/validating files.
func prepareStorage(etc, oldData, defaultConfig, mode, parent string) error {
	pointer := filepath.Join(etc, "storage.path")
	if b, e := readPrivate(pointer, 4096); e == nil {
		dir := strings.TrimSpace(string(b))
		if !filepath.IsAbs(dir) || filepath.Clean(dir) != dir {
			return errors.New("invalid stored directory")
		}
		if dir != oldData {
			if !volumePath.MatchString(dir) || filepath.Base(dir) != "Watch6Gateway" {
				return errors.New("invalid custom stored directory")
			}
			resolved, e := filepath.EvalSymlinks(dir)
			if e != nil || resolved != dir {
				return errors.New("custom storage moved or replaced")
			}
		}
		if e = privateDir(dir); e != nil {
			return e
		}
		_, e = config.Load(filepath.Join(dir, "config.yaml"))
		return e
	} else if !errors.Is(e, os.ErrNotExist) {
		return e
	}
	dest := oldData
	if mode == "custom" {
		var e error
		dest, e = customStorage(parent)
		if e != nil {
			return e
		}
	} else if mode != "" && mode != "managed" {
		return errors.New("invalid storage mode")
	}
	if e := privateDir(dest); e != nil {
		return e
	}
	cfg := filepath.Join(dest, "config.yaml")
	oldCfg := filepath.Join(etc, "config.yaml")
	// A retained custom directory may be reopened only when no legacy data
	// exists; never merge two databases or overwrite user configuration.
	_, oldErr := os.Stat(oldCfg)
	_, newErr := os.Stat(cfg)
	if newErr == nil && oldErr == nil && dest != oldData {
		// Retrying after the final pointer write failed is safe only if every
		// migrated file is still byte-identical to the stopped legacy store.
		for _, pair := range [][2]string{{oldCfg, cfg}, {filepath.Join(oldData, "watch-gateway.db"), filepath.Join(dest, "watch-gateway.db")}, {filepath.Join(oldData, "pair-pepper"), filepath.Join(dest, "pair-pepper")}, {filepath.Join(oldData, "watch-gateway.db-wal"), filepath.Join(dest, "watch-gateway.db-wal")}} {
			a, ae := readPrivate(pair[0], 256<<20)
			b, be := readPrivate(pair[1], 256<<20)
			if errors.Is(ae, os.ErrNotExist) && errors.Is(be, os.ErrNotExist) {
				continue
			}
			if ae != nil || be != nil || !bytes.Equal(a, b) {
				return errors.New("custom directory already contains different data")
			}
		}
		c, e := config.Load(oldCfg)
		if e != nil {
			return e
		}
		if c.HA.TokenFile != "" {
			if e = copyPrivate(filepath.Join(etc, c.HA.TokenFile), filepath.Join(dest, c.HA.TokenFile), 4096); e != nil {
				return e
			}
		}
	}
	if errors.Is(newErr, os.ErrNotExist) {
		if oldErr == nil {
			c, e := config.Load(oldCfg)
			if e != nil {
				return e
			}
			if c.HA.TokenFile != "" {
				if e = copyPrivate(filepath.Join(etc, c.HA.TokenFile), filepath.Join(dest, c.HA.TokenFile), 4096); e != nil {
					return e
				}
			}
			if dest != oldData {
				if e = privateDir(oldData); e != nil {
					return e
				}
				// The package upgrade first stops the old service; lock prevents a
				// concurrent CLI/manual service from changing the database while copied.
				lock, e := os.OpenFile(filepath.Join(oldData, "gateway.lock"), os.O_CREATE|os.O_RDWR, 0600)
				if e != nil {
					return e
				}
				defer lock.Close()
				if e = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); e != nil {
					return errors.New("old gateway is still running")
				}
				for _, name := range []string{"watch-gateway.db", "watch-gateway.db-wal", "pair-pepper"} {
					src := filepath.Join(oldData, name)
					if _, e = os.Lstat(src); errors.Is(e, os.ErrNotExist) {
						continue
					} else if e != nil {
						return e
					}
					if e = copyPrivate(src, filepath.Join(dest, name), 256<<20); e != nil {
						return e
					}
				}
			}
			if e = copyPrivate(oldCfg, cfg, config.MaxConfigBytes); e != nil {
				return e
			}
		} else if errors.Is(oldErr, os.ErrNotExist) {
			for _, name := range []string{"watch-gateway.db", "pair-pepper"} {
				if _, e := os.Lstat(filepath.Join(dest, name)); !errors.Is(e, os.ErrNotExist) {
					return errors.New("existing data lacks its configuration; choose a separate directory")
				}
			}
			b, e := os.ReadFile(defaultConfig)
			if e != nil {
				return e
			}
			if _, e = config.Parse(b); e != nil {
				return e
			}
			if e = atomicPrivate(cfg, b); e != nil {
				return e
			}
		} else {
			return oldErr
		}
	} else if newErr != nil {
		return newErr
	}
	if _, e := config.Load(cfg); e != nil {
		return e
	}
	if e := atomicPrivate(pointer, []byte(dest+"\n")); e != nil {
		return e
	}
	return nil
}
func storagePrepare(args []string) error {
	f := flag.NewFlagSet("storage-prepare", flag.ContinueOnError)
	etc := f.String("etc", "", "")
	data := f.String("legacy-data", "", "")
	def := f.String("default-config", "", "")
	mode := f.String("mode", "managed", "")
	parent := f.String("parent", "", "")
	if e := f.Parse(args); e != nil {
		return e
	}
	if os.Geteuid() == 0 {
		return errors.New("storage preparation requires package user")
	}
	if !filepath.IsAbs(*etc) || !filepath.IsAbs(*data) || !filepath.IsAbs(*def) {
		return errors.New("storage arguments must be absolute")
	}
	if e := prepareStorage(*etc, *data, *def, *mode, *parent); e != nil {
		return fmt.Errorf("storage preparation failed: %w", e)
	}
	return nil
}
