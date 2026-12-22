package providers

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
)

var volumeRE = regexp.MustCompile(`^/vol[1-9][0-9]*$`)

type cpuSample struct{ total, idle uint64 }

func cpuParse(data []byte) (cpuSample, error) {
	first := strings.SplitN(string(data), "\n", 2)[0]
	f := strings.Fields(first)
	if len(f) < 5 || f[0] != "cpu" {
		return cpuSample{}, errors.New("cpu counters unavailable")
	}
	var vals [8]uint64
	for i := 0; i < len(vals) && i+1 < len(f); i++ {
		n, e := strconv.ParseUint(f[i+1], 10, 64)
		if e != nil {
			return cpuSample{}, errors.New("invalid cpu counters")
		}
		vals[i] = n
	}
	var total uint64
	for _, n := range vals {
		total += n
	}
	return cpuSample{total: total, idle: vals[3] + vals[4]}, nil
}
func cpuPercent(a, b cpuSample) (float64, error) {
	if b.total <= a.total || b.idle < a.idle || b.idle-a.idle > b.total-a.total {
		return 0, api.ErrUnavailable
	}
	return 100 * float64((b.total-a.total)-(b.idle-a.idle)) / float64(b.total-a.total), nil
}
func memoryPercent(data []byte) (float64, error) {
	var total, available uint64
	var okT, okA bool
	for _, line := range strings.Split(string(data), "\n") {
		f := strings.Fields(line)
		if len(f) < 2 {
			continue
		}
		switch f[0] {
		case "MemTotal:":
			n, e := strconv.ParseUint(f[1], 10, 64)
			if e == nil {
				total = n
				okT = true
			}
		case "MemAvailable:":
			n, e := strconv.ParseUint(f[1], 10, 64)
			if e == nil {
				available = n
				okA = true
			}
		}
	}
	if !okT || !okA || total == 0 || available > total {
		return 0, api.ErrUnavailable
	}
	return 100 * float64(total-available) / float64(total), nil
}
func value(v float64) api.State { return api.State{State: fmt.Sprintf("%.1f", v), Subtitle: "%"} }
func mounted(path string, info []byte) bool {
	for _, line := range strings.Split(string(info), "\n") {
		f := strings.Fields(line)
		if len(f) > 5 && f[4] == path {
			return true
		}
	}
	return false
}
func diskUsage(path string) (float64, error) {
	if !volumeRE.MatchString(path) || filepath.Clean(path) != path {
		return 0, api.ErrRejected
	}
	st, e := os.Lstat(path)
	if e != nil || !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
		return 0, api.ErrUnavailable
	}
	mounts, e := os.ReadFile("/proc/self/mountinfo")
	if e != nil || !mounted(path, mounts) {
		return 0, api.ErrUnavailable
	}
	var fs syscall.Statfs_t
	if e = syscall.Statfs(path, &fs); e != nil || fs.Blocks == 0 || fs.Bfree > fs.Blocks {
		return 0, api.ErrUnavailable
	}
	// Match df's usable capacity (exclude filesystem-reserved free blocks).
	used := fs.Blocks - fs.Bfree
	available := fs.Bavail
	if used+available == 0 || available > fs.Bfree {
		return 0, api.ErrUnavailable
	}
	return 100 * float64(used) / float64(used+available), nil
}
func ReadMetric(ctx context.Context, it config.Item, started time.Time) (api.State, error) {
	if it.Type != "metric_readonly" || it.Risk != "readonly" {
		return api.State{}, api.ErrRejected
	}
	if ctx.Err() != nil {
		return api.State{}, ctx.Err()
	}
	switch it.Provider {
	case "cpu_percent":
		first, e := os.ReadFile("/proc/stat")
		if e != nil {
			return api.State{}, api.ErrUnavailable
		}
		a, e := cpuParse(first)
		if e != nil {
			return api.State{}, e
		}
		timer := time.NewTimer(150 * time.Millisecond)
		defer timer.Stop()
		select {
		case <-ctx.Done():
			return api.State{}, ctx.Err()
		case <-timer.C:
		}
		second, e := os.ReadFile("/proc/stat")
		if e != nil {
			return api.State{}, api.ErrUnavailable
		}
		b, e := cpuParse(second)
		if e != nil {
			return api.State{}, e
		}
		v, e := cpuPercent(a, b)
		if e != nil {
			return api.State{}, e
		}
		return value(v), nil
	case "mem_percent":
		data, e := os.ReadFile("/proc/meminfo")
		if e != nil {
			return api.State{}, api.ErrUnavailable
		}
		v, e := memoryPercent(data)
		if e != nil {
			return api.State{}, e
		}
		return value(v), nil
	case "disk_usage":
		v, e := diskUsage(it.MountPath)
		if e != nil {
			return api.State{}, e
		}
		return value(v), nil
	case "gateway_status":
		return api.State{State: "running", Subtitle: fmt.Sprintf("%ds", int(time.Since(started).Seconds()))}, nil
	default:
		return api.State{}, api.ErrRejected
	}
}
