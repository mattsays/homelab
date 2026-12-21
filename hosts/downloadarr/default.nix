# The egress plane, on nixarr: the torrent client and the indexers, inside the
# tunnel. Nothing here plays anything.
#
# nixarr declares the services, confines qBittorrent to a WireGuard namespace,
# and syncs Prowlarr's indexers through its API.
{ config, lib, pkgs, inputs, ... }:
let

  # The API keys, plain, in a file that is not in git: nixarr writes its sync
  # manifest into the store, and Nix cannot decrypt sops at evaluation time.
  keys =
    if builtins.pathExists ../../secrets/keys.nix then import ../../secrets/keys.nix else { };

in
{
  imports = [
    ../../modules/arr
    # nixarr has no indexer proxies; this module declares them. It talks to the
    # same Prowlarr, through the file nixarr actually writes.
    ../../modules/prowlarr
    ../../modules/qui
  ];

  # --- the library -------------------------------------------------------
  # /data is a Proxmox bind mount of the host's /srv/media (topology.nix):
  # it exists before systemd starts, at the same path it has everywhere else
  # because the *arr databases store absolute paths and there is no
  # supported remap. No NFS client here any more: the same kernel owns the
  # filesystem, so a hard link is a hard link.

  # --- secrets -----------------------------------------------------------
  sops.secrets = {
    # the whole wg-quick file: nixarr takes it as a path and does the rest
    downloadarr_wireguard.sopsFile = ./secrets.yaml;
    qui_password.sopsFile = ./secrets.yaml;
    prowlarr_password.sopsFile = ./secrets.yaml;
    prowlarr_itatorrents_apikey.sopsFile = ./secrets.yaml;
    prowlarr_retrotoon_apikey.sopsFile = ./secrets.yaml;
    prowlarr_shareisland_apikey.sopsFile = ./secrets.yaml;

    # The indexer list as one JSON document: names, sort names and API keys.
    # Encrypted whole, so none of it is readable in git.
    prowlarr_indexers = {
      sopsFile = ./indexers.enc;
      format = "binary";
    };
  };

  # nixarr's sync talks to Prowlarr over the local API and asserts that the
  # login is not required from localhost.
  # nixarr starts Prowlarr with -data= elsewhere and leaves dataDir at its
  # default, so the module is told where the file really is.
  # The key the lab expects from Prowlarr: written into config.xml before every
  # start, so a fresh instance has it too.
  services.prowlarr.apiKey = keys.prowlarr or null;

  # The indexer list, rendered from sops at activation: this module applies it
  # through the API instead of nixarr's sync, whose manifest keeps secrets in
  # the store.
  services.prowlarr.indexersFile = config.sops.secrets.prowlarr_indexers.path;

  services.prowlarr.configXml = "${config.nixarr.stateDir}/prowlarr/config.xml";

  # EZTV would be next, and it cannot be: Prowlarr 3.0.2 runs the indexer test
  # without the proxy even when proxyId is set, and refuses to save it
  # ("blocked by CloudFlare Protection"). The interface has an "add anyway" that
  # the API does not; it is the one indexer that has to be clicked in.

  # The one indexer nixarr cannot create: its test needs the proxy, which does
  # not exist yet at that point. The module creates it disabled (the test is
  # skipped) and enables it with forceSave against the declared values.
  services.prowlarr.indexers.EZTV = {
    sortName = "eztv";
    fields = {
      "baseSettings.limitsUnit" = 0;
      "torrentBaseSettings.seedRatio" = 1;
      "torrentBaseSettings.seedTime" = 1440;
      "torrentBaseSettings.preferMagnetUrl" = false;
    };
    settings = {
      enable = true;
      priority = 2;
      tags = [ "flare" ];
    };
  };

  # Prowlarr grabs through the client it has inside the same namespace as the
  # tunnel: from the host network that is the bridge address, not 127.0.0.1.
  services.prowlarr.downloadClients.qBittorrent = {
    implementation = "QBittorrent";
    fields = {
      host = "192.168.15.1";
      port = 8085;
      useSsl = false;
      category = "prowlarr";
    };
    # The schema's default is off: a client nobody enabled is a client that
    # never gets a release.
    settings.enable = true;
  };

  # The proxy attaches to an indexer by *sharing a tag* — there is no proxyId in
  # Prowlarr 3.x. Same tag here and on the indexer, and the requests go through
  # FlareSolverr.
  services.prowlarr.indexerProxies.FlareSolverr = {
    implementation = "FlareSolverr";
    fields = {
      host = "http://localhost:8191/";
      requestTimeout = 60;
    };
    settings.tags = [ "flare" ];
  };

  # --- qui ---------------------------------------------------------------
  # nixarr runs qui on the host network and says instances are configured "in
  # the interface": this does it instead. qui reaches qBittorrent through the
  # VPN bridge, at its internal port.
  services.qui.provision = {
    user = "mattia";
    passwordFile = config.sops.secrets.qui_password.path;
    # qui keeps its own copy of the indexers: discovered from Prowlarr, which is
    # where they are declared.
    discoverFrom = {
      url = "http://10.0.46.231:9696";
      apiKey = keys.prowlarr or "";
    };
  };

  services.qui.instances.qbit = {
    host = "http://192.168.15.1:8085";
  };

  services.qui.arr = {
    Sonarr = {
      type = "sonarr";
      baseUrl = "http://10.0.46.232:8989";
      apiKey = keys.sonarr or "";
    };
    Radarr = {
      type = "radarr";
      baseUrl = "http://10.0.46.232:7878";
      apiKey = keys.radarr or "";
    };
  };

  # Authentication lives in Prowlarr's database, not in config.xml: the
  # settings.auth below is written into a file the application no longer reads
  # for this. These values are applied through the API instead.
  #
  # The bypass is the point: through the proxy the request arrives from
  # 10.0.46.201, a private address, so "disabledForLocalAddresses" lets it in
  # without a form. It only does that once an account exists — with none,
  # Prowlarr shows a login nobody can pass.
  services.prowlarr.hostConfig = {
    authenticationMethod = "forms";
    authenticationRequired = "disabledForLocalAddresses";
    username = "mattia";
    password = config.sops.placeholder.prowlarr_password;
    passwordConfirmation = config.sops.placeholder.prowlarr_password;
  };

  services.prowlarr.settings.auth = {
    method = "Forms";
    required = "DisabledForLocalAddresses";
  };

  # --- nixarr ------------------------------------------------------------
  nixarr = {
    enable = true;

    # The media lives on mediarr, over NFS — but the databases must not: SQLite
    # on a network filesystem corrupts under a dropped mount.
    mediaDir = "/data";
    stateDir = "/var/lib/nixarr";

    vpn = {
      enable = true;
      # The provider's file, verbatim, from sops. nixarr hands it to VPN
      # Confinement, which builds the namespace and puts wg-quick inside it.
      wgConf = config.sops.secrets.downloadarr_wireguard.path;
      accessibleFrom = [ "10.0.46.0/24" ];
    };

    prowlarr = {
      enable = true;
      openFirewall = true;

      settings-sync = {
        # The two applications Prowlarr feeds. Their keys are the ones
        # controllarr pins for itself, so the same value lives in one place.
        apps = [
          {
            name = "Sonarr";
            implementation = "Sonarr";
            fields = {
              prowlarrUrl = "http://10.0.46.231:9696";
              baseUrl = "http://10.0.46.232:8989";
              apiKey = keys.sonarr or "";
            };
          }
          {
            name = "Radarr";
            implementation = "Radarr";
            fields = {
              prowlarrUrl = "http://10.0.46.231:9696";
              baseUrl = "http://10.0.46.232:7878";
              apiKey = keys.radarr or "";
            };
          }
        ];
      };
    };

    qbittorrent = {
      enable = true;
      peerPort = 36052;
      openFirewall = false;
      vpn.enable = true;
      # qui in place of the raw WebUI, in the same namespace as the client.
      qui.enable = true;
      # The two *arr live on another host, and qBittorrent asks for a login from
      # anything outside the tunnel's subnet. The lab is allowed in.
      # nixarr fixes the save path at ${mediaDir}/qbittorrent, which is not the
      # layout the library uses. The directories below are the ones mediarr
      # creates and exports.
      extraConfig = {
        Preferences = {
          "WebUI\\AuthSubnetWhitelist" = "192.168.15.0/24,10.0.46.0/24";
          "Downloads\\SavePath" = "/data/downloads/torrents";
          "Downloads\\TempPath" = "/data/downloads/incomplete";
          "Downloads\\TempPathEnabled" = true;
          "Session\\DefaultSavePath" = "/data/downloads/torrents";
          "Session\\TempPath" = "/data/downloads/incomplete";
        };
      };
      # nixarr puts qui on webuiPort; keep the number the route used before.
      webuiPort = 7476;
    };
  };

  # Pin gid 1000 to match mediarr and controllarr (nixarr defaults to 169).
  users.groups.media.gid = lib.mkForce 1000;

  # Group-writable downloads (0664/0775): with fs.protected_hardlinks = 1 on
  # mediarr, radarr/sonarr/cross-seed on controllarr can only hardlink files
  # owned by qbittorrent when group `media` has write permission on them.
  systemd.services.qbittorrent = {
    serviceConfig.UMask = lib.mkForce "0002";
    unitConfig.RequiresMountsFor = [ "/data" ];
  };

  # The sync manifest, rendered by sops so the API keys never reach the store.
  # qui listens on nixarr's webuiPort and nothing opens it: nixarr's
  # openFirewall covers the raw client, which here sits behind qui in the same
  # namespace and is not meant to be reached. The interface is.
  # 7476 qui, 8085 the client itself for the *arr on the other host.
  networking.firewall.allowedTCPPorts = [
    7476
    8085
  ];

  # FlareSolverr is not part of nixarr, and two of the indexers want it.
  services.flaresolverr = {
    enable = true;
    openFirewall = true;
  };

  # The Prowlarr settings sync runs at activation, right after Prowlarr and the
  # two *arr next door have been restarted. It once read an empty API key and
  # failed the whole deploy, then succeeded on the systemd retry. Wait for the
  # endpoints first; the leading `-` is systemd's "ignore this failure" (there
  # is no shell here, so `|| true` would be passed to curl as arguments).
  systemd.services.prowlarr-sync-config.serviceConfig.ExecStartPre = lib.mkBefore [
    "-${pkgs.curl}/bin/curl -s -o /dev/null --retry 30 --retry-delay 2 --retry-connrefused http://127.0.0.1:9696/ping"
    "-${pkgs.curl}/bin/curl -s -o /dev/null --retry 30 --retry-delay 2 --retry-connrefused http://10.0.46.232:8989/ping"
    "-${pkgs.curl}/bin/curl -s -o /dev/null --retry 30 --retry-delay 2 --retry-connrefused http://10.0.46.232:7878/ping"
  ];
}
