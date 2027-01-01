# Wallos: self-hosted subscription tracker with Kanidm OIDC and ntfy reminders.
#
# Runs as the pinned upstream OCI image via Podman. The SQLite database and
# uploaded logos live under /var/lib/wallos so nightly PBS root snapshots cover
# them directly.
{ config, ... }:
{
  virtualisation.oci-containers = {
    backend = "podman";

    containers.wallos = {
      image = "docker.io/bellamy/wallos:6.3.0";
      ports = [ "8282:80" ];
      environmentFiles = [ config.sops.templates."wallos.env".path ];

      environment = {
        TZ = "Europe/Rome";

        # Allow Wallos to reach internal LAN/proxy endpoints for Kanidm OIDC
        # discovery/token exchange and ntfy renewal webhooks.
        SSRF_ALLOWLIST = "id.puccia.org,ntfy.puccia.org";

        # Declarative Kanidm OIDC (client registered in hosts/kanidm/default.nix).
        OIDC_ENABLED = "true";
        OIDC_PROVIDER_NAME = "Kanidm";
        OIDC_ISSUER = "https://id.puccia.org/oauth2/openid/wallos";
        OIDC_CLIENT_ID = "wallos";
        OIDC_REDIRECT_URL = "https://subs.puccia.org/index.php";
        OIDC_SCOPES = "openid profile email";
        OIDC_AUTO_CREATE_USER = "false";
        OIDC_DISABLE_PASSWORD_LOGIN = "false";
      };

      volumes = [
        "/var/lib/wallos/db:/var/www/html/db"
        "/var/lib/wallos/logos:/var/www/html/images/uploads/logos"
      ];
    };
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/wallos 0755 root root -"
    "d /var/lib/wallos/db 0755 root root -"
    "d /var/lib/wallos/logos 0755 root root -"
  ];

  sops.secrets."wallos_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "oidc_client_secret";
  };

  sops.templates."wallos.env" = {
    content = "OIDC_CLIENT_SECRET=${config.sops.placeholder."wallos_oidc_secret"}\n";
    mode = "0400";
    restartUnits = [ "podman-wallos.service" ];
  };

  networking.firewall.allowedTCPPorts = [ 8282 ];
}
