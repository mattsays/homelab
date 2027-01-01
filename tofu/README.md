# tofu/

Working directory for OpenTofu. **Nothing here is versioned** except this file.

| File | Origin |
| --- | --- |
| `config.tf.json` | symlink to the output of `nix build .#infra` |
| `terraform.tfstate` | local state (gitignored) — losing it means re-importing every container |
| `.terraform/`, `.terraform.lock.hcl` | provider cache |

The configuration lives in [`../infra/default.nix`](../infra/default.nix);
`topology.nix` is the source of every value in it.

Run via the flake app from the repository root (reads `proxmox_password` from
`secrets/homelab.yaml` via sops):

```bash
nix run .#infra-apply
```
