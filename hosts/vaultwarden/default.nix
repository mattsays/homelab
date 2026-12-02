{ config, ... }:
{
  services.vaultwarden = {
    enable = true;
    domain = "vw2.puccia.org";

    # ADMIN_TOKEN, written by sops-nix: the admin panel stays reachable but the
    # token is not in the store.
    environmentFile = [ config.sops.templates."vaultwarden.env".path ];

    config = {
      # The module binds ::1 by default; the container is reached by IP.
      ROCKET_ADDRESS = "0.0.0.0";
      ROCKET_PORT = 8222;
      ROCKET_LOG = "critical";

      # One person, no public signup: users are invited from the admin panel.
      SIGNUPS_ALLOWED = false;
      INVITATIONS_ALLOWED = true;
    };
  };

  sops.secrets."vaultwarden_admin_token" = {
    sopsFile = ./secrets.yaml;
    key = "admin_token";
  };

  sops.templates."vaultwarden.env" = {
    content = "ADMIN_TOKEN=${config.sops.placeholder."vaultwarden_admin_token"}\n";
    restartUnits = [ "vaultwarden.service" ];
  };

  networking.firewall.allowedTCPPorts = [ 8222 ];
}
