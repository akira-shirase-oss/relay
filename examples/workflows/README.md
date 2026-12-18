# Example workflows

Copy one into a project's `.relay/workflows/` (or your personal library in
`~/Library/Application Support/Relay/workflows/`) and run it from ⌘K or with
`relay workflow run NAME`. Each run opens its sessions in a folder named after
the workflow.

| File | For | Status |
|---|---|---|
| `relay-ci.json` | this repository | Run end to end while building Relay: tests (88 passing) then a release build, exit codes read with `relay wait`. |
| `service-monitor-dev.json` | Service Monitor | From its README's dev loop (API on 58465, dashboard on 58600, the `monitor` CLI). Not run here. |
| `durable-runner-pilot.json` | Durable Runner | From its README: release build and the pilot story, then the `scripts/check.sh` gate. Not run here. |

The Rust steps put rustup's `cargo` first on PATH: Homebrew's `cargo` ignores
`rust-toolchain.toml`.
