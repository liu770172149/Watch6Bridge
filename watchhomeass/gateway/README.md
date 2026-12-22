# Watch Gateway — M0 implementation

M0 is a **protocol and authorization foundation**, not a functional home controller. All real providers intentionally return unavailable; M1 will integrate HA, sysinfo and WOL. Do not deploy the M0 executable to control equipment.

Build and automated tests are performed in GitHub Actions (no local compilation). CLI and examples are for a dedicated test environment.

- `serve --config config.yaml --data-dir <private-directory>`
- `admin config-check --config config.yaml`
- `admin pair-create --socket <directory>/admin.sock --items study_light,cpu`
- `admin devices --socket <directory>/admin.sock`
- `admin grant --socket <directory>/admin.sock --device <server-device-uuid> --items cpu`
- `admin revoke --socket <directory>/admin.sock --device <server-device-uuid>`
- `admin reload --socket <directory>/admin.sock`

One live pairing code at a time; wrong guesses count against it. Token expires after 90 days by default. A new pairing for the same client revokes its old token and creates a new independent server device ID. Grant item IDs only after reviewing their current config; changing actual item target or risk invalidates its grant.

Production topology: Lucky and fnOS are different hosts on the same LAN. Bind only the fnOS private IP, require backend TLS with verified certificate and exact Lucky IP in trusted_proxies, configure host firewall to allow only Lucky's source IP. Lucky must overwrite untrusted forwarding headers/append the real client address. Never expose the gateway port directly to the Internet. The loopback example is local development only; no deployment was performed.

No Docker, no root network service, no arbitrary scripts, no real credentials in Git. See [V1 detailed plan](../WATCH_HOMEASS_V1_DETAILED_PLAN.md) for M1/M2/M3.
