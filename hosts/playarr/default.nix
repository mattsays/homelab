
# The player. It reads two libraries and writes nothing to either of them: one
# export from mediarr, and the one that lives on someone else's machine.
#
# Silo is the only player this host declares. The server itself is
# modules/silo + pkgs/silo, built from the same upstream revision as the image
# digest it replaces. The old services.jellyfin branch is gone: it was an
# either/or switch, and the choice has been made.
{ config, lib, pkgs, ... }:
let
  # The stable prefix the player sees its libraries under. It is the native
  # equivalent of the Compose MEDIA_CONTAINER_ROOT: the NFS exports are mounted
  # here, and Silo's library folders use these absolute paths.
  mediaDir = "/mnt/media";

  # The encrypted sops file for this host. It does not exist yet, so the sops
  # declarations below are conditional: creating it with the two keys turns
  # them on, and no placeholder or unencrypted secret is ever checked in.
  secretsFile = ./. + "/secrets.yaml";
  haveSecrets = builtins.pathExists secretsFile;
in
{
  imports = [ ../../modules/silo ];

  # --- the libraries ------------------------------------------------------
  # Only the two library trees, never /data itself: the export also holds
  # downloads and games, and the player has no business seeing either. The
  # automount is deliberate: a player must boot even when the far side of the
  # tailnet is asleep, and come up with an empty shelf rather than hang.
  fileSystems."${mediaDir}/movies" = {
    device = "10.0.46.230:/data/movies";
    fsType = "nfs";
    options = [
      "ro"
      "soft"
      "timeo=50"
      "retrans=2"
      "_netdev"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
    ];
  };

  fileSystems."${mediaDir}/tvshows" = {
    device = "10.0.46.230:/data/tvshows";
    fsType = "nfs";
    options = [
      "ro"
      "soft"
      "timeo=50"
      "retrans=2"
      "_netdev"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
    ];
  };

  fileSystems."${mediaDir}/pippo/movies" = {
    device = "100.102.64.96:/home/admin_0/media-stack/automatic-media/movies";
    fsType = "nfs";
    options = [
      "ro"
      "soft"
      "timeo=50"
      "retrans=2"
      "_netdev"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
    ];
  };

  fileSystems."${mediaDir}/pippo/shows" = {
    device = "100.102.64.96:/home/admin_0/media-stack/automatic-media/tv-shows";
    fsType = "nfs";
    options = [
      "ro"
      "soft"
      "timeo=50"
      "retrans=2"
      "_netdev"
      "x-systemd.automount"
      "x-systemd.idle-timeout=600"
    ];
  };

  # The remote library arrives over the tailnet, and this host is a *new* node —
  # unlike mediarr, which inherits the identity of the container it replaces. So
  # it needs its own auth key, and that is the one open item:
  #
  #   sops hosts/playarr/secrets.yaml
  #     tailscale_authkey: tskey-auth-...
  #
  # then uncomment these two lines and deploy:
  #
  #   sops.secrets.playarr_tailscale_authkey.sopsFile = ./secrets.yaml;
  #   services.tailscale.authKeyFile = config.sops.secrets.playarr_tailscale_authkey.path;
  #
  # Without it the host comes up and the remote mount stays empty, which is the
  # failure we want: visible, and only in the player.
  services.tailscale = {
    enable = true;
    openFirewall = true;
  };

  # --- the database -------------------------------------------------------
  # Native PostgreSQL and Redis, not the ones bundled in the image: the dump is
  # a pg_dump, the upgrade is a nixpkgs bump, and the packages are ordinary
  # NixOS services. The server connects over the Unix socket as the silo user,
  # so peer authentication applies and there is no database password.
  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_18;
    # Silo's schema needs it.
    extensions = ps: [ ps.pgvector ];
    ensureDatabases = [ "silo" ];
    ensureUsers = [
      {
        name = "silo";
        ensureDBOwnership = true;
      }
    ];
  };

  # pgvector is not a trusted extension: create it once, as the superuser.
  systemd.services.silo-pgvector = {
    description = "Silo: the pgvector extension in its database";
    wantedBy = [ "multi-user.target" ];
    after = [ "postgresql.service" ];
    requires = [ "postgresql.service" ];
    path = [ config.services.postgresql.package ];
    serviceConfig = {
      Type = "oneshot";
      User = "postgres";
      RemainAfterExit = true;
    };
    script = ''
      psql -d silo -c 'CREATE EXTENSION IF NOT EXISTS vector'
    '';
  };

  services.redis.servers.silo = {
    enable = true;
    bind = "127.0.0.1";
    port = 6379;
  };

  # Quick Sync: the node's iGPU, passed through by topology.nix. The media
  # driver is what jellyfin-ffmpeg picks up as iHD; the compute runtime is the
  # OpenCL path used for tone mapping.
  hardware.graphics = {
    enable = true;
    extraPackages = with pkgs; [
      intel-media-driver
      intel-compute-runtime
    ];
  };

  # --- secrets ------------------------------------------------------------
  # sops owns both values. The file must be created once with:
  #
  #   sops hosts/playarr/secrets.yaml
  #     silo_secret_key: <openssl rand -base64 48>
  #     silo_oidc_client_secret: <the Kanidm client secret>
  #
  # The OIDC value must be the same one Kanidm has for its silo client. The
  # service reads neither file from the Nix store: sops-nix writes them under
  # /run/secrets at activation.
  sops.secrets = lib.mkIf haveSecrets {
    silo_secret_key = {
      sopsFile = secretsFile;
      key = "silo_secret_key";
      owner = "silo";
      mode = "0400";
      restartUnits = [ "silo.service" ];
    };
    silo_oidc_client_secret = {
      sopsFile = secretsFile;
      key = "silo_oidc_client_secret";
      owner = "silo";
      mode = "0400";
      restartUnits = [ "silo.service" ];
    };
  };

  warnings = lib.optional (!haveSecrets)
    "hosts/playarr/secrets.yaml is missing: services.silo has no SECRET_KEY or OIDC client secret and will not start until it is created with sops.";

  services.silo.oidc.clientSecretFile =
    if haveSecrets then config.sops.secrets.silo_oidc_client_secret.path
    else "/run/secrets/silo-oidc-client-secret";
  services.silo.secretKeyFile =
    if haveSecrets then config.sops.secrets.silo_secret_key.path
    else "/var/lib/silo/secret_key";
  services.silo.generateSecretKey = !haveSecrets;

  # --- the player ---------------------------------------------------------
  services.silo = {
    enable = true;

    mediaDir = mediaDir;
    publicUrl = "https://player.puccia.org";
    localUrl = "http://10.0.46.233:8080";
    # Caddy is the only reverse proxy in front of this host.
    trustedProxies = [ "10.0.46.201/32" ];

    redisUrl = "redis://127.0.0.1:6379";

    # One plugin, declared the way the upstream manual describes: one
    # deployment document, the secret as a systemd credential. Kanidm issues
    # one OIDC issuer per client, so the issuer carries the client name.
    #
    # PREREQUISITE, not declared here: the Kanidm client itself. In
    # hosts/kanidm/default.nix add
    #
    #   systems.oauth2.silo = {
    #     displayName = "Silo";
    #     originUrl = "https://player.puccia.org/api/v2/auth/oauth/callback";
    #     originLanding = "https://player.puccia.org/";
    #     basicSecretFile = config.sops.secrets."silo_oidc_secret".path;
    #     scopeMaps.idm_all_persons = [ "openid" "profile" "email" ];
    #   };
    #
    # and put the same client secret in hosts/kanidm/secrets.yaml (key
    # silo_oidc_secret) and hosts/playarr/secrets.yaml (key
    # silo_oidc_client_secret). sops-nix writes the latter under /run/secrets
    # and the sops block above feeds it to systemd as a credential; until the
    # encrypted file exists the service refuses to start, which is the intended
    # visible failure. No placeholder secret is created here.
    #
    # Another official plugin is one more attribute here, for example
    #   plugins."silo.tmdb" = { catalog = "silo"; version = "1.2.31"; };
    # The module merges that set with the OIDC entry above into the same
    # document. Plugin secrets stay fromFile/fromEnv references, never values.
    #
    # The plugin's group rules are deliberately unset: the lab's Kanidm groups
    # are not known here, and a guessed group would either lock everyone out or
    # hand out admin. With both null every authenticated Kanidm account can
    # sign in, and no group grants administrator access. When the groups exist,
    # set oidc.allowedGroups / oidc.adminGroups and add the groups scope to the
    # Kanidm client's scope map.
    oidc = {
      enable = true;
      issuerUrl = "https://id.puccia.org/oauth2/openid/silo";
      clientId = "silo";
      displayName = "Kanidm";
    };

    # The Jellyfin-compatible API keeps Infuse, Findroid and the rest working.
    # The address is the host's LAN address because no Caddy route publishes
    # 8096 yet.
    jellyfin.publicUrl = "http://10.0.46.233:8096";

    transcode = {
      enable = true;
      hwAccel = "qsv";
      hwDevice = "/dev/dri/renderD128";
    };

    serviceDependencies = [
      "postgresql.service"
      "redis-silo.service"
      "silo-pgvector.service"
    ];
  };
}