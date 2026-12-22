// Package providers implements the V1 allowlisted HA, local read-only metrics
// and fixed WOL adapters. It never invokes a shell or Docker.
package providers

import (
	"context"
	"errors"
	"time"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
)

type Backend struct {
	ha      *HAClient
	started time.Time
	wol     *WOL
}

func New(c config.Config, configDir string) (*Backend, error) {
	b := &Backend{started: time.Now(), wol: NewWOL()}
	if c.HA.BaseURL != "" {
		h, e := NewHAClient(c.HA, configDir)
		if e != nil {
			return nil, e
		}
		b.ha = h
	}
	return b, nil
}
func (b *Backend) Close() {
	if b.ha != nil {
		b.ha.Close()
	}
}
func (b *Backend) Read(ctx context.Context, it config.Item) (api.State, error) {
	switch it.Type {
	case "ha_switch", "ha_state", "ha_scene":
		if b.ha == nil {
			return api.State{}, api.ErrUnavailable
		}
		return b.ha.Read(ctx, it)
	case "metric_readonly":
		return ReadMetric(ctx, it, b.started)
	case "wol":
		return b.wol.Read(ctx, it)
	default:
		return api.State{}, errors.New("unknown provider")
	}
}
func (b *Backend) Execute(ctx context.Context, it config.Item, desired string) error {
	switch it.Type {
	case "ha_switch", "ha_scene":
		if b.ha == nil {
			return api.ErrUnavailable
		}
		return b.ha.Execute(ctx, it, desired)
	case "wol":
		if desired != "" {
			return api.ErrRejected
		}
		return b.wol.Send(ctx, it)
	default:
		return api.ErrRejected
	}
}
