# Watch Gateway — M1 implementation

M1 implements the V1 HA read/state, Chinese entity discovery for the admin UI, explicit on/off/scene service calls, fnOS CPU/memory/selected volume and gateway status, and fixed-target WOL. All real deployment and WATCH 6 testing remain pending. No Docker, root network service, arbitrary scripts, or credentials in Git.

**Installation:** use the native x86 FPK from GitHub Actions, not the standalone executable. See [fnOS installation/configuration](../fnos/README.md). CI builds an unsigned local-test package; sign if required by the device.

- First install defaults to forwarding port `:8765` (configurable `1024–65535`) with read-only CPU/memory/gateway status. HA and WOL are disabled until configured explicitly.
- HA supports verified HTTPS or HTTP to a literal private (RFC1918/ULA) or loopback IP, never public HTTP or redirects. Store the dedicated HA bearer in a protected local token file (0600, no symlink); never include actual tokens/URLs in issue logs. HA auth refusal becomes 502 (not watch 401).
- System disk metrics allow only explicit mounted /volN roots. Missing mount is unavailable; TCP WOL probe failure is unknown, not proof of shutdown; no raw Docker or Shell access.
- Production topology: Lucky forwards public HTTPS to `http://<fnOS LAN IP>:<port>` for `/watch/v1/` only. The gateway enforces private LAN / loopback peer connections in the API layer and rejects direct public IP peers or explicit `X-Forwarded-Proto: http`, without requiring Lucky's private IP in UI settings. Never expose the gateway port or the local management UI directly to the public internet.
- Local-only commands: `admin config-check`, `admin pair-create --items study_light,cpu`, `admin devices`, `admin grant --device <server-device-uuid> --items cpu`, `admin revoke --device <server-device-uuid>`, `admin reload` (listener/HA origin changes require restart). Supply private admin socket, never expose it to Lucky.
- One active pairing code; five wrong guesses lock it. Token expires after 90 days by default; pairing rotates previous credentials. Item grants bind the target, risk and HA origin.

No real host has been deployed by this task. M2 is the independent WATCH 6 HAP.
