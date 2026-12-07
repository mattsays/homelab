# RomM: the ROM library, the metadata scraped for it and the saves uploaded
# from the browser. Replaces CT 127, which ran the upstream Docker image with
# MariaDB.
#
# The native package: gunicorn, the RQ worker and scheduler, the library
# watcher, nginx for the frontend and the downloads, PostgreSQL and Redis, all
# as systemd units in one container.
#
# Only the library lives on the 100 GB volume. Covers, saves and the database
# are on the container's root filesystem, which is what the PBS snapshot saves.
{
  config,
  ...
}:
{
  services.romm = {
    enable = true;

    # nginx serves the frontend, the streamed downloads and the /decode
    # endpoint; Caddy terminates TLS and forwards here.
    nginx.virtualHost = "romm.puccia.org";

    # Provider credentials and the OIDC client secret. RomM reads them from the
    # environment only (it has no NixOS option for them), and the module's
    # environmentFile is the option for exactly that — one file, never in the
    # store.
    environmentFile = config.sops.secrets."romm_env".path;

    # Non-secret settings: the module's documented channel for RomM's
    # environment variables.
    extraEnvironment = {
      # TLS ends at Caddy, so the module cannot infer the public URL from the
      # nginx vhost: state it, or the links RomM builds come out as http://.
      ROMM_BASE_URL = "https://romm.puccia.org";
      ROMM_SESSION_SECURE_COOKIE = "true";

      # The old compose enabled these three by hand and RomM defaults them
      # off: without the flags those providers are simply never queried.
      HASHEOUS_API_ENABLED = "true";
      PLAYMATCH_API_ENABLED = "true";
      HLTB_API_ENABLED = "true";

      # Kanidm, like every other application in the fleet. The issuer is per
      # client and the callback is the one RomM serves; Kanidm compares it
      # character by character.
      OIDC_ENABLED = "true";
      OIDC_PROVIDER = "Kanidm";
      OIDC_CLIENT_ID = "romm";
      OIDC_REDIRECT_URI = "https://romm.puccia.org/api/oauth/openid";
      OIDC_SERVER_APPLICATION_URL = "https://id.puccia.org/oauth2/openid/romm";

      # Only people who already have an account may use it. Adding someone is
      # an invitation; a first login does not create an account.
      OIDC_ALLOW_REGISTRATION = "false";

      # Kanidm is the only way in. The recovery, if OIDC ever breaks, is this
      # file: remove the line and deploy. The password hash stays in the
      # database, it is simply not offered.
      DISABLE_USERPASS_LOGIN = "true";
    };
  };

  # The module fixes the library at ${dataDir}/library; the 100 GB volume is
  # attached at /mnt/roms (topology.nix) and bound there.
  fileSystems."/var/lib/romm/library" = {
    device = "/mnt/roms/library";
    fsType = "none";
    options = [ "bind" ];
  };

  # The file holds the provider keys, the session secret and the OIDC client
  # secret, as the VAR=value lines systemd reads.
  sops.secrets."romm_env" = {
    sopsFile = ./secrets.yaml;
    key = "env";
  };

  # nginx, for Caddy only: the API stays on loopback.
  networking.firewall.allowedTCPPorts = [ 80 ];
}
