{ config, ... }:
{
  # Same tool as the legacy container (favonia/cloudflare-ddns), native in NixOS.
  services.cloudflare-ddns = {
    enable = true;

    # Holds CLOUDFLARE_API_TOKEN=... ; not in the Nix store.
    credentialsFile = "/var/lib/secrets/cloudflare-ddns.env";

    domains = [ "ddns.puccia.org" ];
    # DNS only, not proxied: this record is the public address used to reach
    # home (VPN endpoint), so the orange cloud would break it.
    proxied = "false";
    updateCron = "@every 5m";

    # There is no IPv6 on the uplink. Without this the detection fails every
    # five minutes and logs a hint.
    provider.ipv6 = "none";
  };

  # The token is encrypted in hosts/ddns/secrets.yaml for this VMID's key. The
  # container decrypts it itself, at activation: no copy is pushed any more.
  sops.secrets."cloudflare_ddns".sopsFile = ./secrets.yaml;

  # The service wants KEY=value, not the bare value.
  sops.templates."ddns.env" = {
    content = "CLOUDFLARE_API_TOKEN=${config.sops.placeholder."cloudflare_ddns"}\n";
    path = "/var/lib/secrets/cloudflare-ddns.env";
    owner = "root";
    group = "cloudflare-ddns";
    mode = "0440";
    restartUnits = [ "cloudflare-ddns.service" ];
  };
}
