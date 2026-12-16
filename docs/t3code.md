# T3 Code

`t3code` (VMID 223, `10.0.46.223`) is the always-on T3 Code server for long
agent tasks. The agents run in this container; the Mac, phone and browser are
only clients. A thread keeps running when the laptop is turned off, and is
waiting when the client reconnects.

## The host and its volume

The container has 2 cores, 4 GB of RAM and a 16 GB root disk (NixOS only). Its
data lives on a **50 GB volume on `local-lvm`**, mounted at `/mnt/t3code`:

```nix
# topology.nix
t3code = {
  vmid = 223;
  ip = "10.0.46.223";
  cores = 2;
  memory = 4096;
  diskSize = "16G";
  domain = "t3.puccia.org";
  lifecycle = "persistent";
  mountPoints = [
    {
      volume = "local-lvm";
      size = "50G";
      path = "/mnt/t3code";
      backup = false;
    }
  ];
};
```

The volume is `backup = false`: it is **not** in the PBS snapshot. It holds:

- `/mnt/t3code/home` — the `t3` user's home, including `~/.t3` (T3 SQLite
  database, sessions, worktrees, provider profile) and the provider CLIs'
  configuration;
- `/mnt/t3code/projects` — project checkouts for the server.

Credentials and the initial T3 settings are seeded by `t3code-seed` on an empty
volume; if the volume is lost, recreate the container and the seed restores the
credentials from `hosts/t3code/secrets.yaml`. Projects and unpushed branches
are not backed up.

## Running and updating

T3 Code is not installed by the upstream shell script. `pkgs/t3code` packages the
upstream **0.1.15** Linux-x64 release archive (the same version as the Mac's
desktop app, which linked environments expect), and the NixOS service runs it as
the unprivileged `t3` user:

```bash
systemctl status t3code
journalctl -u t3code -f
systemctl restart t3code
```

The package lives in `pkgs/t3code/default.nix`; bump the version and its
`fetchurl` hash when moving to a newer T3 Code release.

## Providers

The container has two providers, enabled in the initial
`/mnt/t3code/home/.t3/userdata/settings.json`:

- **OpenCode 2.3.0** (`opencode`), with the Mac's OpenCode credentials
  (`opencode_auth`, exported with `opencode auth export` and imported once by
  `t3code-seed` when OpenCode has no stored credential);
- **Antigravity CLI** (`agy` **1.5.27**, overridden from the pinned nixpkgs
  because 1.5.13 lacks `usage` and file-backed storage), with the Mac's Google
  OAuth token (`antigravity_oauth_token`), placed in T3's managed Antigravity
  profile at
  `/mnt/t3code/home/.t3/userdata/providers/antigravity/.../antigravity-acp/antigravity-oauth-token`
  if the token file is missing. T3 launches `agy acp` and keeps the sign-in
  isolated from the terminal `~/.gemini`. The T3 launch wrapper also puts
  `nodejs_26` on `PATH`, which T3 needs for Antigravity's browser helper, and
  gives the service a runtime directory for agent scopes (`XDG_RUNTIME_DIR`).

Both values are encrypted for VMID 223 (plus the deploy key and the recovery
key) in `hosts/t3code/secrets.yaml`. T3 is in `linkedEnvironmentsEnabled: true`
mode so the Mac can link it under **Settings → Labs → Linked environments** and
delegate work or move threads here.

To check a CLI as the service user:

```bash
ssh root@10.0.46.223
su -s /bin/sh t3 -c 'HOME=/mnt/t3code/home T3CODE_HOME=/mnt/t3code/home/.t3 t3 status --json'
```

## Access

There are three ways in, all configured for this host:

- **LAN / private network**: the service runs with `--lan` (`T3CODE_LAN=true`),
  so it listens on `0.0.0.0:3773`, accepts only loopback/LAN/tailnet clients,
  and announces `http://10.0.46.223:3773` as a direct endpoint. Clients learn
  this route through T3 Connect and prefer it at home, falling back to the
  relay when away. A client can also add it manually with **Settings →
  Environments → Homelab → Add route** using a pairing QR/code from `t3 pair`
  (Address `10.0.46.223:3773`). The port stays private to the lab network and
  pairing is still required.
- **Caddy, internal only**: `https://t3.puccia.org` → `10.0.46.223:3773`
  (`hosts/t3code/routes.nix`, with `flush_interval -1` for streaming). It is
  reachable on the LAN or through the lab's WireGuard/sing-box/Tailscale routes,
  never from the public internet.
- **T3 Connect**: the server dials out through `cloudflared` (provided by the
  Nix wrapper and `T3CODE_CLOUDFLARED_PATH`); no port forwarding. On the server
  the T3 CLI files a host request:

  ```bash
  su -s /bin/sh t3 -c 'HOME=/mnt/t3code/home T3CODE_HOME=/mnt/t3code/home/.t3 t3 connect --for you@example.com'
  ```

  Approve the verification code in the account menu → **T3 Connect** on a
  signed-in device; the running `t3code` service polls the request and links
  itself. The code is valid for seven days. The command may end with
  `Background service not ready` because this host uses the NixOS `t3code`
  service instead of `t3 service install`; the request has already been saved
  before that message and the running service picks it up.

Pair a client from the host (or use T3 Connect after approval). To link the Mac
as an agent peer, open **Settings → Labs → Linked environments** and use
`t3 environment link https://t3.puccia.org --pairing-code <code> --access full-access`.
For project work, clone repositories under `/mnt/t3code/projects` (or clone from
the T3 client), and push branches before rebuilding the container/volume.
