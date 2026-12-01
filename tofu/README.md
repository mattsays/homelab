# tofu/

Working directory for OpenTofu. **Nothing here is versioned** except this file.

| File | Origin |
| --- | --- |
| `config.tf.json` | symlink to the output of `nix build .#infra` |
| `terraform.tfstate` | local state (gitignored) — losing it means re-importing every container |
| `.terraform/`, `.terraform.lock.hcl` | provider cache |

The configuration lives in [`../infra/default.nix`](../infra/default.nix);
`topology.nix` is the source of every value in it.

```bash
nix build --print-out-paths .#infra           # the JSON
ln -sfn "$(nix build --print-out-paths .#infra)" config.tf.json

# the token is the same one the legacy tree uses, composed for bpg
eval "$(grep -E '^token_(id|secret)' ../terraform/secrets.tfvars \
  | sed -E 's/^token_id *= *"?([^"]*)"?/TID=\1/; s/^token_secret *= *"?([^"]*)"?/TSEC=\1/')"
export TF_VAR_proxmox_token="$TID=$TSEC"

tofu plan
tofu apply
```
