# The control plane: the two *arr that decide what to fetch, when, and in which
# quality. They hold the tuning — indexers, quality profiles, custom formats,
# history — which is ~500 MB of database and none of the media.
{ config, lib, pkgs, ... }:
let
  # The Italian language custom formats. TRaSH publishes French and German ones
  # but not this, so they are ours — declared here and handed to recyclarr
  # through a local "custom-formats" provider, the documented way to add
  # formats the guides do not have.
  languageFormats = pkgs.linkFarm "recyclarr-custom-formats" [
    {
      name = "language-italian.json";
      path = pkgs.writeText "language-italian.json" (builtins.toJSON {
        trash_id = "a1b2c3d4e5f60718293a4b5c6d7e8f90";
        name = "Language: Italian";
        specifications = [
          {
            name = "Italian";
            implementation = "LanguageSpecification";
            negate = false;
            required = false;
            fields.value = 5;
          }
        ];
      });
    }
    {
      name = "language-not-italian.json";
      path = pkgs.writeText "language-not-italian.json" (builtins.toJSON {
        trash_id = "b2c3d4e5f60718293a4b5c6d7e8f90a1";
        name = "Language: Not Italian";
        specifications = [
          {
            name = "Italian";
            implementation = "LanguageSpecification";
            negate = true;
            required = false;
            fields.value = 5;
          }
        ];
      });
    }
  ];

  keys =
    if builtins.pathExists ../../secrets/keys.nix then import ../../secrets/keys.nix else { };
in
{
  imports = [
    ../../modules/arr
    ../../modules/crossseed
  ];

  # Same export, same path, read-write: this is the host that moves finished
  # downloads into the library, with a hard link when the filesystem allows it.

  # A privileged container can mount rpc_pipefs, so the userspace NFS stack
  # works and this is just a filesystem: systemd generates data.mount, the
  # services order themselves with RequiresMountsFor, and the kernel asks
  # mount.nfs for the address.
  fileSystems."/data" = {
    device = "10.0.46.230:/data";
    fsType = "nfs";
    options = [
      "rw"
      "hard"
      "noatime"
      "nfsvers=4.2"
      "_netdev"
      "x-systemd.mount-timeout=30"
    ];
  };

  # Shared with qbittorrent and mediarr: the group is what lets an imported
  # file stay writable for the client that is still seeding it.
  users.groups.media = {
    gid = 1000;
  };


  # --- the two services ---------------------------------------------------
  # Group-writable by default, and never started before the library is mounted:
  # a service that comes up without /data creates a second, empty library in
  # its own root filesystem.
  #
  # environmentFiles carries the API key. The file is rendered by sops below, and
  # the servarr module maps SONARR__APIKEY onto the <ApiKey> element. A secret
  # never goes through `settings`, which lands in the world-readable store.
  #
  # No login from the local network. Be aware of what "local" means once the
  # proxy is in front: every request arrives from 10.0.46.201, a private
  # address, so the bypass applies to whatever came from outside as well. The
  # API is unaffected either way — it authenticates with the key, not a session.
  services.sonarr = {
    enable = true;
    group = "media";
    openFirewall = true;
    environmentFiles = [ config.sops.templates."sonarr.env".path ];

    # What a rebuilt instance needs before it can accept anything: without it
    # the first import lands in the container's own filesystem. The path is the
    # one the old database already records, so a copied database stays valid.
    rootFolders = [ "/data/tvshows" ];
    # The key the declarative pieces share: Prowlarr's applications, recyclarr,
    # cross-seed.
    pinApiKey = true;

    # Authentication enabled, and the login is the identity provider's. These
    # values are written into config.xml before the application starts: the file
    # is read at startup, whereas a method set later through the API is kept in
    # memory and reported back as the old one.
    # The same qBittorrent Prowlarr uses, in the tunnel's namespace.
    downloadClient = {
      name = "qBittorrent";
      implementation = "QBittorrent";
      host = "10.0.46.231";
      port = 8085;
      # The category stays the application's default (tv-sonarr, radarr): it is
      # the one its importer looks for.
    };

    oidc = {
      authority = "https://id.puccia.org/oauth2/openid/sonarr";
      clientId = "sonarr";
      trustedNetworks = "10.0.46.0/24";
      authorizedUser = "mattia.sicoli@gmail.com";
    };

  };

  services.radarr = {
    enable = true;
    group = "media";
    openFirewall = true;
    environmentFiles = [ config.sops.templates."radarr.env".path ];
    rootFolders = [ "/data/movies" ];

    downloadClient = {
      name = "qBittorrent";
      implementation = "QBittorrent";
      host = "10.0.46.231";
      port = 8085;
      # The category stays the application's default.
    };

    oidc = {
      authority = "https://id.puccia.org/oauth2/openid/radarr";
      clientId = "radarr";
      trustedNetworks = "10.0.46.0/24";
      authorizedUser = "mattia.sicoli@gmail.com";
    };


    pinApiKey = true;
  };

  # --- cross-seed ---------------------------------------------------------
  # It belongs here and not on downloadarr: the work it does is scheduling —
  # it asks the *arr what they have and the indexers what exists — and this is
  # the host that already does that (recyclarr, the accounts, the sync). The
  # library is mounted here at the same paths, so its hardlinks land on the
  # same filesystem, and qBittorrent is one API call away on the other host.
  #
  # The Torznab feeds are built at start-up from Prowlarr's own indexers: their
  # ids are assigned at runtime, and a hardcoded list goes stale the first time
  # an indexer is recreated.
  services.crossseed = {
    enable = true;
    dataDir = "/data/downloads/torrents";
    linkDir = "/data/downloads/cross-seed";

    prowlarr = {
      url = "http://10.0.46.231:9696";
      apiKeyFile = config.sops.secrets.prowlarr_apikey.path;
    };
    sonarr = {
      url = "http://10.0.46.232:8989";
      apiKeyFile = config.sops.secrets.sonarr_apikey.path;
    };
    radarr = {
      url = "http://10.0.46.232:7878";
      apiKeyFile = config.sops.secrets.radarr_apikey.path;
    };
    apiKeyFile = config.sops.secrets.crossseed_apikey.path;
  };

  # --- recyclarr ----------------------------------------------------------
  # The TRaSH guides, applied. It is the one piece that is *not* about our
  # library: it creates the community profiles next to ours, with their quality
  # sizes and their custom format scores, and keeps them updated from upstream.
  #
  # The profiles are matched by trash_id, so they cannot touch the profiles we
  # tuned by hand — those have different names. Two are declared here, the most
  # common pair; the rest are one line each from the same catalogue.
  #
  #   quality_profiles[].trash_id from https://trash-guides.info
  #
  # The keys come from the same secrets file as the services above, through the
  # module's _secret substitution: they never reach the store.
  # Four profiles per application: an Italian-only pair and a pair that prefers
  # Italian but accepts English. The two custom formats that decide this are in
  # the arr module (they have no trash_id, so recyclarr cannot create them, but
  # it adopts them by name and leaves their scores alone).
  services.recyclarr = {
    enable = true;
    schedule = "daily";

    configuration = {
      sonarr.main = {
        base_url = "http://127.0.0.1:8989";
        # Inline and not through _secret: the module substitutes secrets with jq,
        # which turns the whole file into JSON, and recyclarr then finds no
        # instances at all — without an error.
        api_key = keys.sonarr;
        quality_definition.type = "series";

        quality_profiles = [
          # The 1080p pair are the guide's profile twice: same quality structure,
          # a different language filter. Sonarr's guide has no HD Bluray + WEB.
          {
            trash_id = "72dae194fc92bf828f32cde7744e51a1";
            name = "ITA 1080p";
            min_format_score = 1;
            reset_unmatched_scores.enabled = false;
          }
          {
            trash_id = "72dae194fc92bf828f32cde7744e51a1";
            name = "MULTI 1080p";
            min_format_score = 0;
            reset_unmatched_scores.enabled = false;
          }
          # The stepped chains. A manual profile cannot name a quality group
          # (recyclarr reports it invalid), so each quality is listed, and the
          # Remux is named differently by the two applications.
          {
            name = "ITA 4K";
            min_format_score = 1;
            reset_unmatched_scores.enabled = false;
            # until_quality is the cutoff: without it recyclarr sends cutoff 0
            # and the application answers 400, which aborts the whole instance.
            upgrade = {
              allowed = true;
              until_quality = "Bluray-2160p";
              until_score = 10000;
            };
            qualities = [
              { name = "WEBDL-2160p"; }
              { name = "WEBRip-2160p"; }
              { name = "Bluray-2160p"; }
              { name = "Bluray-2160p Remux"; }
              { name = "WEBDL-1080p"; }
              { name = "WEBRip-1080p"; }
              { name = "Bluray-1080p"; }
              { name = "Bluray-1080p Remux"; }
              { name = "WEBDL-720p"; }
              { name = "WEBRip-720p"; }
              { name = "Bluray-720p"; }
            ];
          }
          {
            name = "MULTI 4K";
            min_format_score = 0;
            reset_unmatched_scores.enabled = false;
            # until_quality is the cutoff: without it recyclarr sends cutoff 0
            # and the application answers 400, which aborts the whole instance.
            upgrade = {
              allowed = true;
              until_quality = "Bluray-2160p";
              until_score = 10000;
            };
            qualities = [
              { name = "WEBDL-2160p"; }
              { name = "WEBRip-2160p"; }
              { name = "Bluray-2160p"; }
              { name = "Bluray-2160p Remux"; }
              { name = "WEBDL-1080p"; }
              { name = "WEBRip-1080p"; }
              { name = "Bluray-1080p"; }
              { name = "Bluray-1080p Remux"; }
              { name = "WEBDL-720p"; }
              { name = "WEBRip-720p"; }
              { name = "Bluray-720p"; }
            ];
          }
        ];

        # The Italian formats are ours, so their scores are written here: +1000
        # where Italian should win, -10000 where it is mandatory (in the ITA
        # profiles a release without Italian can never reach min_format_score).
        custom_formats = [
          {
            trash_ids = [ "a1b2c3d4e5f60718293a4b5c6d7e8f90" ];
            assign_scores_to = [
              { name = "ITA 1080p"; score = 1000; }
              { name = "ITA 4K"; score = 1000; }
              { name = "MULTI 1080p"; score = 1000; }
              { name = "MULTI 4K"; score = 1000; }
            ];
          }
          {
            trash_ids = [ "b2c3d4e5f60718293a4b5c6d7e8f90a1" ];
            assign_scores_to = [
              { name = "ITA 1080p"; score = -10000; }
              { name = "ITA 4K"; score = -10000; }
            ];
          }
        ];
      };
      radarr.movies = {
        base_url = "http://127.0.0.1:7878";
        # Inline and not through _secret: the module substitutes secrets with jq,
        # which turns the whole file into JSON, and recyclarr then finds no
        # instances at all — without an error.
        api_key = keys.radarr;
        quality_definition.type = "movie";

        quality_profiles = [
          # The 1080p pair are the guide's profile twice: same quality structure,
          # a different language filter. Sonarr's guide has no HD Bluray + WEB.
          {
            trash_id = "d1d67249d3890e49bc12e275d989a7e9";
            name = "ITA 1080p";
            min_format_score = 1;
            reset_unmatched_scores.enabled = false;
          }
          {
            trash_id = "d1d67249d3890e49bc12e275d989a7e9";
            name = "MULTI 1080p";
            min_format_score = 0;
            reset_unmatched_scores.enabled = false;
          }
          # The stepped chains. A manual profile cannot name a quality group
          # (recyclarr reports it invalid), so each quality is listed, and the
          # Remux is named differently by the two applications.
          {
            name = "ITA 4K";
            min_format_score = 1;
            reset_unmatched_scores.enabled = false;
            # until_quality is the cutoff: without it recyclarr sends cutoff 0
            # and the application answers 400, which aborts the whole instance.
            upgrade = {
              allowed = true;
              until_quality = "Bluray-2160p";
              until_score = 10000;
            };
            qualities = [
              { name = "WEBDL-2160p"; }
              { name = "WEBRip-2160p"; }
              { name = "Bluray-2160p"; }
              { name = "Remux-2160p"; }
              { name = "WEBDL-1080p"; }
              { name = "WEBRip-1080p"; }
              { name = "Bluray-1080p"; }
              { name = "Remux-1080p"; }
              { name = "WEBDL-720p"; }
              { name = "WEBRip-720p"; }
              { name = "Bluray-720p"; }
            ];
          }
          {
            name = "MULTI 4K";
            min_format_score = 0;
            reset_unmatched_scores.enabled = false;
            # until_quality is the cutoff: without it recyclarr sends cutoff 0
            # and the application answers 400, which aborts the whole instance.
            upgrade = {
              allowed = true;
              until_quality = "Bluray-2160p";
              until_score = 10000;
            };
            qualities = [
              { name = "WEBDL-2160p"; }
              { name = "WEBRip-2160p"; }
              { name = "Bluray-2160p"; }
              { name = "Remux-2160p"; }
              { name = "WEBDL-1080p"; }
              { name = "WEBRip-1080p"; }
              { name = "Bluray-1080p"; }
              { name = "Remux-1080p"; }
              { name = "WEBDL-720p"; }
              { name = "WEBRip-720p"; }
              { name = "Bluray-720p"; }
            ];
          }
        ];

        # The Italian formats are ours, so their scores are written here: +1000
        # where Italian should win, -10000 where it is mandatory (in the ITA
        # profiles a release without Italian can never reach min_format_score).
        custom_formats = [
          {
            trash_ids = [ "a1b2c3d4e5f60718293a4b5c6d7e8f90" ];
            assign_scores_to = [
              { name = "ITA 1080p"; score = 1000; }
              { name = "ITA 4K"; score = 1000; }
              { name = "MULTI 1080p"; score = 1000; }
              { name = "MULTI 4K"; score = 1000; }
            ];
          }
          {
            trash_ids = [ "b2c3d4e5f60718293a4b5c6d7e8f90a1" ];
            assign_scores_to = [
              { name = "ITA 1080p"; score = -10000; }
              { name = "ITA 4K"; score = -10000; }
            ];
          }
        ];
      };
    };
  };

  # recyclarr reads its settings from the configuration directory, and the
  # module does not expose them. The file is generated and linked, never edited:
  # the folder it points at is the store path built above.
  environment.etc."recyclarr-settings.yml".text = ''
    resource_providers:
      - name: italian-formats-sonarr
        type: custom-formats
        service: sonarr
        path: ${languageFormats}
      - name: italian-formats-radarr
        type: custom-formats
        service: radarr
        path: ${languageFormats}
  '';

  systemd.tmpfiles.rules = [
    "L+ /var/lib/recyclarr/settings.yml - - - - /etc/recyclarr-settings.yml"
  ];

  systemd.services = {
    sonarr = {
      serviceConfig.UMask = lib.mkForce "0002";
      unitConfig.RequiresMountsFor = [ "/data" ];
    };
    radarr = {
      serviceConfig.UMask = lib.mkForce "0002";
      unitConfig.RequiresMountsFor = [ "/data" ];
    };
    # recyclarr writes its config out of the credentials at start: keep it
    # readable by nobody but the service.
    recyclarr = {
      serviceConfig.UMask = "0077";

      # The TRaSH provider reads the guides by cloning their repository, and
      # without git in the unit's PATH the clone fails, is retried once, and is
      # then abandoned — with exit status 0, so nothing looks wrong.
      path = lib.mkAfter [ pkgs.git ];

    };
  };



  # --- the keys -----------------------------------------------------------
  # The API keys are pinned and shared: Prowlarr, on the other host, needs them
  # to add Sonarr and Radarr as applications, and the player will need them for
  # requests. Left alone, each application generates its own on first start and
  # nobody else can know it.
  #
  # Both live in hosts/controllarr/secrets.yaml, encrypted to this host's VMID
  # key. Use the values the old instance already has: Prowlarr registered those.
  sops.secrets = {
    # cross-seed's own API key, so the daemon can be driven without a session.
    crossseed_apikey.sopsFile = ./secrets.yaml;
    # Prowlarr's, for the Torznab feeds cross-seed searches.
    prowlarr_apikey.sopsFile = ./secrets.yaml;
    # The password of the local account: the way in when the identity provider
    # is unreachable, and the same one Prowlarr uses.
    prowlarr_password.sopsFile = ./secrets.yaml;
    # The two OIDC clients. The module sets owner and mode; the file is ours.
    sonarr_oidc_secret.sopsFile = ./secrets.yaml;
    radarr_oidc_secret.sopsFile = ./secrets.yaml;
    sonarr_apikey.sopsFile = ./secrets.yaml;
    radarr_apikey.sopsFile = ./secrets.yaml;
  };

  # One environment file per service, rendered at activation. systemd reads it
  # as root before dropping privileges, so it never needs to be world-readable.
  sops.templates = {
    "sonarr.env" = {
      content = "SONARR__APIKEY=${config.sops.placeholder.sonarr_apikey}";
    };
    "radarr.env" = {
      content = "RADARR__APIKEY=${config.sops.placeholder.radarr_apikey}";
    };
  };
}

