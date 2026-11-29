# Security Policy

## Supported Versions

Only the latest release on `main` receives security updates.

## Reporting a Vulnerability

Please report security issues privately through GitHub Security Advisories for `stefanoshea/xclane` rather than opening a public issue.

## Built-In Security & Privacy Guarantees

- **Secret & environment hygiene (`EnvSanitizer`)**: `.last-env.json` stores only variable names and salted SHA-256 hashes with POSIX `0600` permissions, never plaintext environment values.
- **Path & symlink containment**:
  - `WorktreeMirror` validates relative paths and blocks symlink parent escapes on write-back.
  - `XcodeGUIWatcher` rejects path-traversal lease IDs.
  - `SimulatorPool` validates UDIDs and rejects traversal characters.
  - `XCLaneMCPServer` `xclane_job(action: "log")` canonicalizes symlinks, enforces containment under `<root>/<repo>/logs/*.log`, verifies regular-file status before reading, and streams bounded tails.

## Automated & Regular Security Reviews

Every PR/push (`ci.yml`), tag release (`release.yml`), and weekly Monday cron (`security.yml`) runs:

1. `python3 scripts/security-audit.py --history` (scans repository text files for local `/Users/<username>` or `/home/<username>` paths, non-noreply/non-example emails, credentials/keys/tokens, forbidden key/env files, PNG metadata text chunks, and git commit author/committer history).
2. `python3 scripts/sync-embedded-plugin.py --check`.
3. `swift test --no-parallel --filter "Security Hardening"`.

Run a local pre-commit check anytime with:

```sh
python3 scripts/security-audit.py --history
```
