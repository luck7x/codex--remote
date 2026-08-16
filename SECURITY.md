# Security

Remote Codex binds ttyd and the session API to `127.0.0.1`; remote access is expected to go through Tailnet-only Tailscale Serve.

## Credentials

- Use the official Tailscale and OpenAI interactive login flows.
- Do not commit `.env`, API keys, Tailscale Auth Keys, cookies, generated state files, logs, or customer URLs.
- `.env.example` intentionally contains blank optional fields only.
- The setup scripts do not read or persist Tailscale/OpenAI passwords.

## Reporting

Do not open a public issue containing credentials, private Tailnet names, machine hostnames, customer paths, or logs. Revoke any exposed credential before reporting the problem.
