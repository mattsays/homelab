# Pinning a version

Two knobs, with different scope. Both start the same way: add a release train as
an input.

```nix
# flake.nix, in inputs
nixpkgs-25-11.url = "github:NixOS/nixpkgs/nixos-25.11";
```

`specialArgs = { inherit inputs; }` in `mkHost` is what makes `inputs.*`
reachable from a host module.

## One package (the common case)

Swap the package for that host only. Everything else keeps following the host's
own train.

```nix
# hosts/spoolman/default.nix
{ inputs, ... }:
{
  nixpkgs.overlays = [
    (final: prev: {
      spoolman = inputs.nixpkgs-25-11.legacyPackages.x86_64-linux.spoolman;
    })
  ];
}
```

This is the pattern when the module has **no `package` option**: `services.spoolman`
uses `pkgs.spoolman` directly, so the overlay is the only lever. When a module
does have `services.<name>.package`, prefer it — it is more explicit and does not
touch the rest of the package set.

Verify before deploying:

```bash
nix eval --raw .#nixosConfigurations.spoolman.config.systemd.services.spoolman.serviceConfig.ExecStart
# .../python3.12-spoolman-0.22.1/bin/spoolman --host 0.0.0.0 --port 7912
```

## The whole host

Pin every package on that host to a train, which is what you want when a service
is too entangled to separate:

```nix
nixpkgs.pkgs = inputs.nixpkgs-25-11.legacyPackages.x86_64-linux;
```

## What it costs

- One extra nixpkgs **per train**, not per package. Two services from the same
  train share the input.
- That input is evaluated and downloaded separately: a slower eval and a second
  copy of nixpkgs in the store (~40 MB of source).

## The trap: downgrades and state

Pinning down is not free for a service with a database. Spoolman migrates its
schema forward with alembic and has no downgrade path; starting 0.22.1 on a
database already at 0.23.1 can fail. It worked here only because the database was
empty.

Rule: before pinning *back*, take a `pct snapshot` and know how you would restore
the data. Pinning *forward* later is the easy direction.

## Where to look when it goes wrong

```bash
nix eval --raw .#nixosConfigurations.<svc>.config.systemd.services.<unit>.serviceConfig.ExecStart
```

The store path in `ExecStart` is the version that will actually run. If it still
shows the host's package, the overlay is not reaching that module — usually
because the module references a differently named attribute.
