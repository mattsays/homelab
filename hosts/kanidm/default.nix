# Identity provider for the lab: OIDC (and LDAP, for whoever needs it) in one
# place. It replaces both LLDAP and PocketID; those containers are gone now, so
# every client should be registered here.
#
# Kanidm serves HTTPS itself, with a certificate of its own issued through
# Cloudflare DNS-01 (the same account the proxy uses); Caddy forwards to it and
# keeps the public name. The origin/domain must match that name: WebAuthn and
# the OIDC issuer are derived from them and cannot be changed later without
# breaking every registered credential.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  services.kanidm = {
    # The provisioning tool writes the admin passwords through the patched
    # build; the plain package refuses to do it.
    package = pkgs.kanidmWithSecretProvisioning_1_12;

    server = {
      enable = true;
      settings = {
        bindaddress = "0.0.0.0:8443";
        domain = "id.puccia.org";
        origin = "https://id.puccia.org";

        # Issued below through Cloudflare DNS-01, the same way the proxy gets
        # its wildcard. Kanidm reads these files at startup.
        tls_chain = "/var/lib/acme/id.puccia.org/fullchain.pem";
        tls_key = "/var/lib/acme/id.puccia.org/key.pem";

        # Caddy forwards the client address; without this every request looks
        # like it came from the proxy.
        http_client_address_info.x-forward-for = [ "10.0.46.201" ];
      };
    };

    # The CLI is the only administration surface this version has: the web UI
    # is the end-user portal. The package also gives /etc/kanidm/config.
    client = {
      enable = true;
      settings.uri = "https://id.puccia.org";
    };

    provision = {
      enable = true;
      adminPasswordFile = config.sops.secrets."kanidm_admin_pass".path;
      idmAdminPasswordFile = config.sops.secrets."kanidm_idm_admin_pass".path;

      # User accounts live in hosts/kanidm/persons.enc (sops): this JSON is
      # merged into the provisioning state so names and email addresses stay
      # out of the Nix store and git history.
      extraJsonFile = config.sops.secrets."kanidm_provision_extra".path;

      systems.oauth2.homebox = {
        displayName = "Homebox";
        # Kanidm compares the redirect_uri exactly against this value: it is
        # the callback, not the site root.
        originUrl = "https://home.puccia.org/api/v1/users/login/oidc/callback";
        originLanding = "https://home.puccia.org/";
        basicSecretFile = config.sops.secrets."hbox_oidc_secret".path;

        # Everyone may use the client, with the claims Homebox needs: the email
        # is what lets it adopt the existing account on the first login.
        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      systems.oauth2.immich = {
        displayName = "Immich";
        # The callback Immich serves, compared exactly.
        originUrl = "https://photos.puccia.org/auth/login";
        originLanding = "https://photos.puccia.org/";
        basicSecretFile = config.sops.secrets."immich_oidc_secret".path;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      systems.oauth2.romm = {
        displayName = "RomM";
        # The callback RomM serves for the authorization code; Kanidm compares
        # it character by character.
        originUrl = "https://romm.puccia.org/api/oauth/openid";
        originLanding = "https://romm.puccia.org/";
        basicSecretFile = config.sops.secrets."romm_oidc_secret".path;

        # RomM matches its account on the email claim.
        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      systems.oauth2.romarr = {
        displayName = "ROMarr";
        # The callback ROMarr serves for the authorization code; Kanidm
        # compares it character by character.
        originUrl = "https://romarr.puccia.org/oidc/callback";
        originLanding = "https://romarr.puccia.org/";
        basicSecretFile = config.sops.secrets."romarr_oidc_secret".path;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      # The two *arr. Their callback is the one ASP.NET's OpenID Connect
      # handler uses by default, and Kanidm compares it character by character.
      systems.oauth2.sonarr = {
        displayName = "Sonarr";
        # The application trusts X-Forwarded-Proto from the proxy network, so it
        # builds its redirect_uri over https and this is the only form it sends.
        originUrl = "https://sonarr.puccia.org/signin-oidc";
        originLanding = "https://sonarr.puccia.org/";
        basicSecretFile = config.sops.secrets."sonarr_oidc_secret".path;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      systems.oauth2.radarr = {
        displayName = "Radarr";
        # The application trusts X-Forwarded-Proto from the proxy network, so it
        # builds its redirect_uri over https and this is the only form it sends.
        originUrl = "https://radarr.puccia.org/signin-oidc";
        originLanding = "https://radarr.puccia.org/";
        basicSecretFile = config.sops.secrets."radarr_oidc_secret".path;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      # The file cloud. user_oidc serves its callback at
      # /apps/user_oidc/code, and Kanidm compares the redirect URI exactly.
      systems.oauth2.nextcloud = {
        displayName = "Nextcloud";
        originUrl = "https://cloud.puccia.org/apps/user_oidc/code";
        originLanding = "https://cloud.puccia.org/";
        basicSecretFile = config.sops.secrets."nextcloud_oidc_secret".path;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      # The monitoring hub. PocketBase's callback is fixed at
      # /api/oauth2-redirect, and Kanidm compares it exactly.
      systems.oauth2.beszel = {
        displayName = "Beszel";
        originUrl = "https://beszel.puccia.org/api/oauth2-redirect";
        originLanding = "https://beszel.puccia.org/";
        basicSecretFile = config.sops.secrets."beszel_oidc_secret".path;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      # The player. The callback is the one Silo's OIDC plugin serves with the
      # stable binding, and Kanidm compares it character by character.
      systems.oauth2.silo = {
        displayName = "Silo";
        originUrl = "https://player.puccia.org/api/v2/auth/oauth/callback";
        originLanding = "https://player.puccia.org/";
        basicSecretFile = config.sops.secrets."silo_oidc_secret".path;

        # Everyone may sign in. The player has no administrator group of its
        # own, so access is the Kanidm account and nothing else.
        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };

      # Subscription tracker. Wallos v6.3.0 handles the OIDC callback on
      # /index.php and does not send PKCE parameters.
      systems.oauth2.wallos = {
        displayName = "Wallos";
        originUrl = "https://subs.puccia.org/index.php";
        originLanding = "https://subs.puccia.org/";
        basicSecretFile = config.sops.secrets."wallos_oidc_secret".path;
        allowInsecureClientDisablePkce = true;

        scopeMaps.idm_all_persons = [
          "openid"
          "profile"
          "email"
        ];
      };
    };
  };

  security.acme = {
    acceptTerms = true;
    defaults.email = "certs@puccia.org";
    certs."id.puccia.org" = {
      domain = "id.puccia.org";
      dnsProvider = "cloudflare";
      environmentFile = "/var/lib/acme/cloudflare.env";
      # The server runs as this user and must be able to read key.pem.
      group = "kanidm";
      # lego discovers the zone through the SOA record; this container asks
      # dnsmasq, which is authoritative for puccia.org but has no SOA, and the
      # lookup lands on "org". Ask Cloudflare's resolver instead.
      dnsResolver = "1.1.1.1:53";
      # The authoritative check asks for the zone's NS, and inside the lab the
      # answer is our own dnsmasq (dns.puccia.org), which the public
      # nameservers do not know. Let the CA do its own validation.
      dnsAuthoritativePropagationCheck = false;
      # A renewed certificate is only picked up when the server restarts.
      reloadServices = [ "kanidm.service" ];
    };
  };

  sops.secrets."cloudflare_acme" = {
    sopsFile = ./secrets.yaml;
    key = "cloudflare_acme";
  };

  sops.templates."acme.env" = {
    content = "CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."cloudflare_acme"}\n";
    path = "/var/lib/acme/cloudflare.env";
    owner = "root";
    group = "acme";
    mode = "0440";
    restartUnits = [ "acme-id.puccia.org.service" ];
  };

  # lego finds the Cloudflare zone by asking for the SOA of id.puccia.org. Inside
  # the lab that question reaches dnsmasq, which is authoritative for
  # puccia.org but has no SOA, so the walk goes up to "org" and lego looks for a
  # zone called "org". Give the ACME unit a public resolver of its own instead
  # of changing what the whole lab resolves.
  environment.etc."resolv-lego.conf".text = ''
    nameserver 1.1.1.1
    nameserver 9.9.9.9
  '';

  systemd.services."acme-order-renew-id.puccia.org".serviceConfig.BindReadOnlyPaths = lib.mkAfter [
    "/etc/resolv-lego.conf:/etc/resolv.conf"
  ];

  # The module bind-mounts the two certificate files into the unit, and systemd
  # resolves those paths when it sets up the namespace: the certificate has to
  # exist before the server starts, so the ACME service goes first.
  systemd.services.kanidm = {
    # acme-<name> only lays down a self-signed placeholder; the real order is
    # acme-order-renew-<name>. Wait for both, or the server starts with the
    # placeholder and Caddy refuses to trust it.
    wants = [
      "acme-id.puccia.org.service"
      "acme-order-renew-id.puccia.org.service"
    ];
    after = lib.mkAfter [
      "acme-id.puccia.org.service"
      "acme-order-renew-id.puccia.org.service"
    ];
  };

  sops.secrets."kanidm_admin_pass" = {
    sopsFile = ./secrets.yaml;
    key = "admin_password";
    owner = "kanidm";
    mode = "0400";
  };

  # Owned by the daemon: the provisioning runs as kanidm and reads these to
  # register the clients. A root-only file is unreadable there, and the client
  # simply never appears.
  sops.secrets."sonarr_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."radarr_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."immich_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "immich_oidc_secret";
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."hbox_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "hbox_oidc_secret";
    # read by the provisioning tool, which runs as this user
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."romm_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "romm_oidc_secret";
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."romarr_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "romarr_oidc_secret";
    owner = "kanidm";
    mode = "0400";
  };

  # The client secret the provisioning writes into Silo's client. The value
  # must be the one Silo sends, so it is the same string as
  # silo_oidc_client_secret in hosts/playarr/secrets.yaml.
  sops.secrets."silo_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "silo_oidc_secret";
    owner = "kanidm";
    mode = "0400";
  };

  # The client secret user_oidc sends; the same value is in
  # hosts/nextcloud/secrets.yaml.
  sops.secrets."nextcloud_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    owner = "kanidm";
    mode = "0400";
  };

  # The client secret of the monitoring hub; its copy lives in Beszel's
  # database, which is where PocketBase keeps the OAuth2 provider settings.
  sops.secrets."beszel_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."wallos_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."kanidm_idm_admin_pass" = {
    sopsFile = ./secrets.yaml;
    key = "idm_admin_password";
    owner = "kanidm";
    mode = "0400";
  };

  # The people, as the JSON the provisioning tool merges into its state. The
  # file is encrypted whole (sops binary mode): no names survive in git.
  sops.secrets."kanidm_provision_extra" = {
    sopsFile = ./persons.enc;
    format = "binary";
    owner = "kanidm";
    mode = "0400";
  };

  # --- offsite backup (Backblaze B2 + restic) ------------------------------
  sops.secrets."b2_key_id".sopsFile = ./secrets.yaml;
  sops.secrets."b2_app_key".sopsFile = ./secrets.yaml;
  sops.secrets."restic_password".sopsFile = ./secrets.yaml;

  sops.templates."kanidm-restic.env" = {
    content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder."b2_key_id"}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder."b2_app_key"}
    '';
    mode = "0400";
  };

  services.restic.backups.kanidm = {
    initialize = true;
    repository = "s3:s3.eu-central-003.backblazeb2.com/puccia-kanidm";
    passwordFile = config.sops.secrets."restic_password".path;
    environmentFile = config.sops.templates."kanidm-restic.env".path;
    backupPrepareCommand = ''
      install -d -m 0700 /var/backup/kanidm
      ${pkgs.sqlite}/bin/sqlite3 /var/lib/kanidm/kanidm.db \
        ".backup '/var/backup/kanidm/kanidm.db'"
    '';
    paths = [ "/var/backup/kanidm/kanidm.db" ];
    pruneOpts = [
      "--keep-daily 7"
      "--keep-weekly 4"
      "--keep-monthly 6"
    ];
    timerConfig = {
      OnCalendar = "02:30";
      Persistent = true;
    };
  };

  systemd.services.restic-backups-kanidm.onFailure = [
    "backup-notify-failure@%n.service"
  ];

  networking.firewall.allowedTCPPorts = [ 8443 ];
}
