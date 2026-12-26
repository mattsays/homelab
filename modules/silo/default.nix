{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.silo;
  isApiMode = cfg.mode == "integrated" || cfg.mode == "api";
  isNodeMode = cfg.mode == "transcode" || cfg.mode == "proxy";

  jsonFormat = pkgs.formats.json { };
  prov = cfg.pluginProvisioning;

  pluginProvisionSpec = jsonFormat.generate "silo-plugin-provision.json" {
    baseUrl = "http://127.0.0.1:${toString cfg.port}";
    includeApprovedCommunityPlugins = prov.includeApprovedCommunityPlugins;
    repositories = map (r: {
      url = r.url;
      display_name = r.displayName;
      enabled = r.enabled;
    }) prov.repositories;
    plugins = lib.mapAttrs (
      _id: p: {
        archive = if p.archive != null then toString p.archive else null;
        archiveUrl = p.archiveUrl;
        repository = p.repository;
        version = p.version;
        enabled = p.enabled;
        updatePolicy = p.updatePolicy;
        config = p.config;
        secretFiles = lib.mapAttrs (_schema: m: lib.mapAttrs (_k: toString) m) p.secretFiles;
        authBinding = p.authBinding;
        taskBindings = p.taskBindings;
      }
    ) prov.plugins;
  };

  pluginProvisionScript = pkgs.writeScript "silo-plugin-provision" ''
    #!${lib.getExe pkgs.python3}
    import json
    import mimetypes
    import os
    import sys
    import time
    import urllib.error
    import urllib.request
    import uuid

    SPEC_PATH = os.environ["SILO_PROVISION_SPEC"]
    TOKEN_FILE = os.environ["SILO_ADMIN_TOKEN_FILE"]
    WAIT_TIMEOUT = int(os.environ.get("SILO_PROVISION_WAIT_SECONDS", "1200"))

    with open(SPEC_PATH, "r", encoding="utf-8") as f:
        spec = json.load(f)

    BASE = spec["baseUrl"].rstrip("/")

    with open(TOKEN_FILE, "r", encoding="utf-8") as f:
        TOKEN = f.read().rstrip("\r\n")
    if not TOKEN:
        print("silo-plugin-provision: admin token file is empty", file=sys.stderr)
        sys.exit(1)

    def req(method, path, body=None, headers=None, content_type="application/json"):
        hdrs = {"Authorization": f"Bearer {TOKEN}", "Accept": "application/json"}
        if headers:
            hdrs.update(headers)
        data = None
        if body is not None:
            if isinstance(body, (bytes, bytearray)):
                data = body
            else:
                data = json.dumps(body).encode("utf-8")
            if content_type:
                hdrs["Content-Type"] = content_type
        r = urllib.request.Request(BASE + path, data=data, headers=hdrs, method=method)
        try:
            with urllib.request.urlopen(r, timeout=120) as resp:
                raw = resp.read()
                if not raw:
                    return None
                return json.loads(raw.decode("utf-8"))
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"{method} {path} -> HTTP {e.code}: {err_body}") from e

    def wait_health():
        deadline = time.monotonic() + WAIT_TIMEOUT
        while time.monotonic() < deadline:
            try:
                with urllib.request.urlopen(BASE + "/api/v1/health", timeout=5) as resp:
                    if 200 <= resp.status < 300:
                        return
            except Exception:
                pass
            time.sleep(2)
        raise RuntimeError(f"Silo health check did not pass within {WAIT_TIMEOUT}s")

    def list_paginated(path):
        items = []
        cursor = None
        for _ in range(100):
            url = path + (f"?cursor={cursor}" if cursor else "")
            data = req("GET", url) or {}
            page = data.get("items") or []
            items.extend(page)
            cursor = data.get("next_cursor")
            if not cursor:
                break
        return items

    def upload_archive(file_path):
        boundary = "----silo-nix-" + uuid.uuid4().hex
        filename = os.path.basename(file_path)
        ctype = mimetypes.guess_type(filename)[0] or "application/octet-stream"
        with open(file_path, "rb") as f:
            file_bytes = f.read()
        parts = [
            f"--{boundary}\r\n".encode(),
            f'Content-Disposition: form-data; name="archive"; filename="{filename}"\r\n'.encode(),
            f"Content-Type: {ctype}\r\n\r\n".encode(),
            file_bytes,
            f"\r\n--{boundary}--\r\n".encode(),
        ]
        body = b"".join(parts)
        return req("POST", "/api/v2/admin/plugins/uploads", body=body, content_type=f"multipart/form-data; boundary={boundary}")

    def read_secret(path):
        with open(path, "r", encoding="utf-8") as f:
            return f.read().rstrip("\r\n")

    wait_health()

    if spec.get("includeApprovedCommunityPlugins") is not None:
        req(
            "PUT",
            "/api/v2/admin/plugins/catalog-settings",
            body={"include_approved_community_plugins": spec["includeApprovedCommunityPlugins"]},
            headers={"If-Match": "*"},
        )

    repos = list_paginated("/api/v2/admin/plugins/repositories")
    repo_by_url = {r.get("url"): r for r in repos if r.get("url")}
    for desired in spec.get("repositories") or []:
        url = desired["url"]
        if url in repo_by_url:
            continue
        created = req(
            "POST",
            "/api/v2/admin/plugins/repositories",
            body={
                "url": url,
                "display_name": desired["display_name"],
                "enabled": desired.get("enabled", True),
            },
        )
        if created:
            repo_by_url[url] = created

    installs = list_paginated("/api/v2/admin/plugins/installations")
    install_by_pid = {i.get("plugin_id"): i for i in installs if i.get("plugin_id")}

    for pid, p in (spec.get("plugins") or {}).items():
        inst = install_by_pid.get(pid)
        archive = p.get("archive")
        archive_url = p.get("archiveUrl")
        repo_url = p.get("repository")
        version = p.get("version")

        if archive:
            inst = upload_archive(archive)
            if inst:
                install_by_pid[pid] = inst
        elif archive_url:
            if inst is None or (version and inst.get("version") != version):
                inst = req("POST", "/api/v2/admin/plugins/installations", body={"archive_url": archive_url})
                if inst:
                    install_by_pid[pid] = inst
        elif repo_url:
            if repo_url not in repo_by_url:
                raise RuntimeError(f"Repository {repo_url!r} for plugin {pid!r} not found")
            if inst is None or (version and inst.get("version") != version):
                payload = {
                    "repository_id": str(repo_by_url[repo_url]["id"]),
                    "plugin_id": pid,
                }
                if version:
                    payload["version"] = version
                inst = req("POST", "/api/v2/admin/plugins/installations", body=payload)
                if inst:
                    install_by_pid[pid] = inst

        if inst is None:
            print(f"silo-plugin-provision: plugin {pid!r} not installed; skipping configuration", file=sys.stderr)
            continue

        iid = inst["id"]

        state_patch = {}
        if p.get("enabled") is not None:
            state_patch["enabled"] = p["enabled"]
        if p.get("updatePolicy") is not None:
            state_patch["update_policy"] = p["updatePolicy"]
        if state_patch:
            req("PUT", f"/api/v2/admin/plugins/installations/{iid}", body=state_patch)

        cfg_map = p.get("config") or {}
        sec_map = p.get("secretFiles") or {}
        schema_keys = sorted(set(cfg_map.keys()) | set(sec_map.keys()))
        for schema in schema_keys:
            entry = dict(cfg_map.get(schema) or {})
            for sk, spath in (sec_map.get(schema) or {}).items():
                entry[sk] = read_secret(spath)
            req("PUT", f"/api/v2/admin/plugins/installations/{iid}/config", body={schema: entry})

        if p.get("authBinding") is not None:
            req("PUT", f"/api/v2/admin/plugins/installations/{iid}/auth-binding", body=p["authBinding"])

        for cap_id, binding in (p.get("taskBindings") or {}).items():
            req("PUT", f"/api/v2/admin/plugins/installations/{iid}/task-bindings/{cap_id}", body=binding)

    print("silo-plugin-provision: done")
  '';

  envSettings =
    {
      MODE = cfg.mode;
      PORT = toString cfg.port;
      JF_PORT = toString cfg.jellyfinPort;
      ABS_PORT = toString cfg.audiobookshelfPort;
      SILO_NET_DIRECT_UDP_PORT = toString cfg.directUdpPort;
      SILO_TRANSCODE_DIR = cfg.transcodeDir;
      SILO_DOWNLOAD_ARTIFACT_DIR = cfg.downloadArtifactDir;
      SILO_ARTWORK_PATH = "${cfg.stateDir}/artwork";
      SILO_PLUGIN_CACHE_DIR = "${cfg.stateDir}/plugins";
    }
    // lib.optionalAttrs (cfg.secretKeyFile != null) {
      SECRET_KEY_FILE = cfg.secretKeyFile;
    }
    // lib.optionalAttrs (cfg.coreUrl != null) {
      SILO_CORE_URL = cfg.coreUrl;
    }
    // lib.optionalAttrs (cfg.nodeKeyFile != null) {
      SILO_NODE_KEY_FILE = cfg.nodeKeyFile;
    }
    // lib.optionalAttrs (cfg.database.createLocally) {
      DATABASE_URL = "postgres://${cfg.user}@/${cfg.database.name}?host=/run/postgresql";
    }
    // lib.optionalAttrs (!cfg.database.createLocally && cfg.database.url != null) {
      DATABASE_URL = cfg.database.url;
    }
    // lib.optionalAttrs (!cfg.database.createLocally && cfg.database.urlFile != null) {
      DATABASE_URL_FILE = cfg.database.urlFile;
    }
    // lib.optionalAttrs (cfg.redis.createLocally) {
      REDIS_URL = "unix:///run/redis-silo/redis.sock";
    }
    // lib.optionalAttrs (!cfg.redis.createLocally && cfg.redis.url != null) {
      REDIS_URL = cfg.redis.url;
    }
    // lib.optionalAttrs (!cfg.redis.createLocally && cfg.redis.urlFile != null) {
      REDIS_URL_FILE = cfg.redis.urlFile;
    }
    // lib.optionalAttrs (cfg.meilisearch.createLocally) {
      SILO_SEARCH_PROVIDER = "meilisearch";
      SILO_MEILISEARCH_URL = "http://${config.services.meilisearch.listenAddress}:${toString config.services.meilisearch.listenPort}";
      SILO_MEILISEARCH_INDEX = cfg.meilisearch.index;
    }
    // lib.optionalAttrs (!cfg.meilisearch.createLocally && cfg.meilisearch.url != null) {
      SILO_SEARCH_PROVIDER = "meilisearch";
      SILO_MEILISEARCH_URL = cfg.meilisearch.url;
      SILO_MEILISEARCH_INDEX = cfg.meilisearch.index;
    }
    // lib.optionalAttrs (cfg.meilisearch.apiKeyFile != null) {
      SILO_MEILISEARCH_API_KEY_FILE = cfg.meilisearch.apiKeyFile;
    }
    // lib.optionalAttrs (cfg.hardwareAcceleration.enable && !isNodeMode) {
      SILO_HW_ACCEL = cfg.hardwareAcceleration.type;
    }
    // lib.optionalAttrs (cfg.hardwareAcceleration.enable && !isNodeMode && cfg.hardwareAcceleration.device != null) {
      SILO_HW_DEVICE = cfg.hardwareAcceleration.device;
    }
    // lib.optionalAttrs (cfg.hardwareAcceleration.enable && cfg.mode == "transcode") {
      SILO_NODE_HW_ACCEL = cfg.hardwareAcceleration.type;
    }
    // lib.optionalAttrs (cfg.hardwareAcceleration.enable && cfg.mode == "transcode" && cfg.hardwareAcceleration.device != null) {
      SILO_NODE_HW_DEVICE = cfg.hardwareAcceleration.device;
    }
    // lib.optionalAttrs (cfg.configFile != null) {
      SILO_CONFIG_FILE = cfg.configFile;
    }
    // lib.optionalAttrs (cfg.transcodeNodesFile != null) {
      SILO_TRANSCODE_NODES_FILE = cfg.transcodeNodesFile;
    }
    // lib.optionalAttrs (cfg.settings.serverName != null) {
      SILO_SERVER_NAME = cfg.settings.serverName;
    }
    // lib.optionalAttrs (cfg.settings.publicUrl != null) {
      SILO_PUBLIC_URL = cfg.settings.publicUrl;
    }
    // lib.optionalAttrs (cfg.settings.localUrl != null) {
      SILO_LOCAL_URL = cfg.settings.localUrl;
    }
    // lib.optionalAttrs (cfg.settings.webMediaUrl != null) {
      SILO_WEB_MEDIA_URL = cfg.settings.webMediaUrl;
    }
    // lib.optionalAttrs (cfg.settings.logLevel != null) {
      SILO_LOG_LEVEL = cfg.settings.logLevel;
    }
    // lib.optionalAttrs (cfg.settings.logFormat != null) {
      SILO_LOG_FORMAT = cfg.settings.logFormat;
    }
    // lib.optionalAttrs (cfg.settings.trustedProxies != null) {
      SILO_TRUSTED_PROXIES = lib.concatStringsSep "," cfg.settings.trustedProxies;
    }
    // lib.optionalAttrs (cfg.settings.signupEnabled != null) {
      SILO_SIGNUP_ENABLED = lib.boolToString cfg.settings.signupEnabled;
    }
    // lib.optionalAttrs (cfg.settings.jellyfinEnabled != null) {
      SILO_JELLYFIN_ENABLED = lib.boolToString cfg.settings.jellyfinEnabled;
    }
    // lib.optionalAttrs (cfg.settings.jellyfinPublicUrl != null) {
      SILO_JELLYFIN_PUBLIC_URL = cfg.settings.jellyfinPublicUrl;
    }
    // lib.optionalAttrs (cfg.settings.jellyfinServerName != null) {
      SILO_JELLYFIN_SERVER_NAME = cfg.settings.jellyfinServerName;
    }
    // lib.optionalAttrs (cfg.settings.audiobookshelfEnabled != null) {
      SILO_AUDIOBOOKSHELF_ENABLED = lib.boolToString cfg.settings.audiobookshelfEnabled;
    }
    // lib.optionalAttrs (cfg.settings.syncEnabled != null) {
      SILO_SYNC_ENABLED = lib.boolToString cfg.settings.syncEnabled;
    }
    // lib.optionalAttrs (cfg.settings.lanDiscovery != null) {
      SILO_LAN_DISCOVERY = lib.boolToString cfg.settings.lanDiscovery;
    }
    // lib.optionalAttrs (cfg.settings.dialogueEnabled != null) {
      SILO_DIALOGUE_ENABLED = lib.boolToString cfg.settings.dialogueEnabled;
    }
    // lib.optionalAttrs (cfg.settings.metricsListen != null) {
      SILO_METRICS_LISTEN = cfg.settings.metricsListen;
    }
    // lib.optionalAttrs (cfg.settings.debugListen != null) {
      SILO_DEBUG_LISTEN = cfg.settings.debugListen;
    }
    // lib.optionalAttrs (cfg.settings.backup.enabled != null) {
      SILO_BACKUP_ENABLED = lib.boolToString cfg.settings.backup.enabled;
    }
    // lib.optionalAttrs (cfg.settings.backup.beforeUpgrade != null) {
      SILO_BACKUP_BEFORE_UPGRADE = lib.boolToString cfg.settings.backup.beforeUpgrade;
    }
    // lib.optionalAttrs (cfg.settings.backup.time != null) {
      SILO_BACKUP_TIME = cfg.settings.backup.time;
    }
    // lib.optionalAttrs (cfg.settings.backup.keep != null) {
      SILO_BACKUP_KEEP = toString cfg.settings.backup.keep;
    }
    // lib.optionalAttrs (cfg.settings.backup.includeSubtitles != null) {
      SILO_BACKUP_INCLUDE_SUBTITLES = lib.boolToString cfg.settings.backup.includeSubtitles;
    }
    // lib.optionalAttrs (cfg.settings.backup.includeIntroFingerprints != null) {
      SILO_BACKUP_INCLUDE_INTRO_FINGERPRINTS = lib.boolToString cfg.settings.backup.includeIntroFingerprints;
    }
    # SMTP
    // lib.optionalAttrs (cfg.settings.smtp.enabled != null) {
      SILO_SMTP_ENABLED = lib.boolToString cfg.settings.smtp.enabled;
    }
    // lib.optionalAttrs (cfg.settings.smtp.host != null) {
      SILO_SMTP_HOST = cfg.settings.smtp.host;
    }
    // lib.optionalAttrs (cfg.settings.smtp.port != null) {
      SILO_SMTP_PORT = toString cfg.settings.smtp.port;
    }
    // lib.optionalAttrs (cfg.settings.smtp.security != null) {
      SILO_SMTP_SECURITY = cfg.settings.smtp.security;
    }
    // lib.optionalAttrs (cfg.settings.smtp.user != null) {
      SILO_SMTP_USER = cfg.settings.smtp.user;
    }
    // lib.optionalAttrs (cfg.settings.smtp.passwordFile != null) {
      SILO_SMTP_PASSWORD_FILE = cfg.settings.smtp.passwordFile;
    }
    // lib.optionalAttrs (cfg.settings.smtp.fromAddress != null) {
      SILO_SMTP_FROM_ADDRESS = cfg.settings.smtp.fromAddress;
    }
    // lib.optionalAttrs (cfg.settings.smtp.fromName != null) {
      SILO_SMTP_FROM_NAME = cfg.settings.smtp.fromName;
    }
    # Discord
    // lib.optionalAttrs (cfg.settings.discord.clientId != null) {
      SILO_DISCORD_CLIENT_ID = cfg.settings.discord.clientId;
    }
    // lib.optionalAttrs (cfg.settings.discord.clientSecretFile != null) {
      SILO_DISCORD_CLIENT_SECRET_FILE = cfg.settings.discord.clientSecretFile;
    }
    // lib.optionalAttrs (cfg.settings.discord.botTokenFile != null) {
      SILO_DISCORD_BOT_TOKEN_FILE = cfg.settings.discord.botTokenFile;
    }
    # Artwork & S3 storage
    // lib.optionalAttrs (cfg.settings.storage.artworkStorage != null) {
      SILO_ARTWORK_STORAGE = cfg.settings.storage.artworkStorage;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.endpoint != null) {
      SILO_S3_PUBLIC_ENDPOINT = cfg.settings.storage.public.endpoint;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.readEndpoint != null) {
      SILO_S3_PUBLIC_READ_ENDPOINT = cfg.settings.storage.public.readEndpoint;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.region != null) {
      SILO_S3_PUBLIC_REGION = cfg.settings.storage.public.region;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.bucket != null) {
      SILO_S3_PUBLIC_BUCKET = cfg.settings.storage.public.bucket;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.keyPrefix != null) {
      SILO_S3_PUBLIC_KEY_PREFIX = cfg.settings.storage.public.keyPrefix;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.pathStyle != null) {
      SILO_S3_PUBLIC_PATH_STYLE = lib.boolToString cfg.settings.storage.public.pathStyle;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.accessKey != null) {
      SILO_S3_PUBLIC_ACCESS_KEY = cfg.settings.storage.public.accessKey;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.secretKeyFile != null) {
      SILO_S3_PUBLIC_SECRET_KEY_FILE = cfg.settings.storage.public.secretKeyFile;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.urlAuth != null) {
      SILO_S3_PUBLIC_URL_AUTH = cfg.settings.storage.public.urlAuth;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.tokenSecretFile != null) {
      SILO_S3_PUBLIC_TOKEN_SECRET_FILE = cfg.settings.storage.public.tokenSecretFile;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.tokenParam != null) {
      SILO_S3_PUBLIC_TOKEN_PARAM = cfg.settings.storage.public.tokenParam;
    }
    // lib.optionalAttrs (cfg.settings.storage.public.tokenTtl != null) {
      SILO_S3_PUBLIC_TOKEN_TTL = toString cfg.settings.storage.public.tokenTtl;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.endpoint != null) {
      SILO_S3_PRIVATE_ENDPOINT = cfg.settings.storage.private.endpoint;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.region != null) {
      SILO_S3_PRIVATE_REGION = cfg.settings.storage.private.region;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.bucket != null) {
      SILO_S3_PRIVATE_BUCKET = cfg.settings.storage.private.bucket;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.keyPrefix != null) {
      SILO_S3_PRIVATE_KEY_PREFIX = cfg.settings.storage.private.keyPrefix;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.pathStyle != null) {
      SILO_S3_PRIVATE_PATH_STYLE = lib.boolToString cfg.settings.storage.private.pathStyle;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.accessKey != null) {
      SILO_S3_PRIVATE_ACCESS_KEY = cfg.settings.storage.private.accessKey;
    }
    // lib.optionalAttrs (cfg.settings.storage.private.secretKeyFile != null) {
      SILO_S3_PRIVATE_SECRET_KEY_FILE = cfg.settings.storage.private.secretKeyFile;
    }
    # Metadata & recommendations
    // lib.optionalAttrs (cfg.settings.metadata.tmdbApiKeyFile != null) {
      SILO_TMDB_API_KEY_FILE = cfg.settings.metadata.tmdbApiKeyFile;
    }
    // lib.optionalAttrs (cfg.settings.metadata.mdblistApiKeyFile != null) {
      SILO_MDBLIST_API_KEY_FILE = cfg.settings.metadata.mdblistApiKeyFile;
    }
    // lib.optionalAttrs (cfg.settings.recommendations.enabled != null) {
      SILO_RECOMMENDATIONS_ENABLED = lib.boolToString cfg.settings.recommendations.enabled;
    }
    // lib.optionalAttrs (cfg.settings.recommendations.provider != null) {
      SILO_RECOMMENDATIONS_PROVIDER = cfg.settings.recommendations.provider;
    }
    // lib.optionalAttrs (cfg.settings.recommendations.model != null) {
      SILO_RECOMMENDATIONS_MODEL = cfg.settings.recommendations.model;
    }
    # Playback, scanner, matcher
    // lib.optionalAttrs (cfg.settings.playback.ffmpegPath != null) {
      SILO_FFMPEG_PATH = cfg.settings.playback.ffmpegPath;
    }
    // lib.optionalAttrs (cfg.settings.playback.transcodeEnabled != null) {
      SILO_TRANSCODE_ENABLED = lib.boolToString cfg.settings.playback.transcodeEnabled;
    }
    // lib.optionalAttrs (cfg.settings.playback.downloadArtifactMaxBytes != null) {
      SILO_DOWNLOAD_ARTIFACT_MAX_BYTES = toString cfg.settings.playback.downloadArtifactMaxBytes;
    }
    // lib.optionalAttrs (cfg.settings.scanner.realtimeMonitoring != null) {
      SILO_SCANNER_REALTIME_MONITORING = lib.boolToString cfg.settings.scanner.realtimeMonitoring;
    }
    // lib.optionalAttrs (cfg.settings.scanner.workers != null) {
      SILO_SCANNER_WORKERS = toString cfg.settings.scanner.workers;
    }
    // lib.optionalAttrs (cfg.settings.matcher.workers != null) {
      SILO_MATCHER_WORKERS = toString cfg.settings.matcher.workers;
    }
    # Per-process DB pools
    // lib.optionalAttrs (cfg.settings.database.maxConnections != null) {
      SILO_DB_MAX_CONNECTIONS = toString cfg.settings.database.maxConnections;
    }
    // lib.optionalAttrs (cfg.settings.database.userDbPoolMaxOpen != null) {
      SILO_USERDB_POOL_MAX_OPEN = toString cfg.settings.database.userDbPoolMaxOpen;
    }
    # Node tuning
    // lib.optionalAttrs (cfg.settings.node.name != null) {
      SILO_NODE_NAME = cfg.settings.node.name;
    }
    // lib.optionalAttrs (cfg.settings.node.url != null) {
      SILO_NODE_URL = cfg.settings.node.url;
    }
    // lib.optionalAttrs (cfg.settings.node.group != null) {
      SILO_NODE_GROUP = cfg.settings.node.group;
    }
    // lib.optionalAttrs (cfg.settings.node.sourceAccess != null) {
      SILO_NODE_SOURCE_ACCESS = cfg.settings.node.sourceAccess;
    }
    // lib.optionalAttrs (cfg.settings.node.maxTranscodes != null) {
      SILO_NODE_MAX_TRANSCODES = toString cfg.settings.node.maxTranscodes;
    }
    // lib.optionalAttrs (cfg.settings.node.maxStreams != null) {
      SILO_NODE_MAX_STREAMS = toString cfg.settings.node.maxStreams;
    }
    // lib.optionalAttrs (cfg.settings.node.maxBandwidthKbps != null) {
      SILO_NODE_MAX_BANDWIDTH_KBPS = toString cfg.settings.node.maxBandwidthKbps;
    }
    // lib.optionalAttrs (cfg.settings.node.downloadArtifactDir != null) {
      SILO_NODE_DOWNLOAD_ARTIFACT_DIR = cfg.settings.node.downloadArtifactDir;
    }
    // lib.optionalAttrs (cfg.settings.node.downloadArtifactMaxBytes != null) {
      SILO_NODE_DOWNLOAD_ARTIFACT_MAX_BYTES = toString cfg.settings.node.downloadArtifactMaxBytes;
    }
    // lib.optionalAttrs (cfg.settings.node.hwAccel != null) {
      SILO_NODE_HW_ACCEL = cfg.settings.node.hwAccel;
    }
    // lib.optionalAttrs (cfg.settings.node.hwDevice != null) {
      SILO_NODE_HW_DEVICE = cfg.settings.node.hwDevice;
    }
    # Network
    // lib.optionalAttrs (cfg.settings.network.tcpCongestion != null) {
      SILO_NET_TCP_CONGESTION = cfg.settings.network.tcpCongestion;
    }
    // lib.optionalAttrs (cfg.settings.network.tcpSendBuffer != null) {
      SILO_NET_TCP_SEND_BUFFER = cfg.settings.network.tcpSendBuffer;
    }
    // lib.optionalAttrs (cfg.settings.network.peerUrl != null) {
      SILO_PEER_URL = cfg.settings.network.peerUrl;
    }
    # Runtime / Go / migrations / profiling
    // lib.optionalAttrs (cfg.settings.runtime.goMemLimit != null) {
      GOMEMLIMIT = cfg.settings.runtime.goMemLimit;
    }
    // lib.optionalAttrs (cfg.settings.runtime.goGC != null) {
      GOGC = toString cfg.settings.runtime.goGC;
    }
    // lib.optionalAttrs (cfg.settings.runtime.migrateTimeout != null) {
      SILO_MIGRATE_TIMEOUT = cfg.settings.runtime.migrateTimeout;
    }
    // lib.optionalAttrs (cfg.settings.runtime.migrationWait != null) {
      SILO_MIGRATION_WAIT = cfg.settings.runtime.migrationWait;
    }
    // lib.optionalAttrs (cfg.settings.runtime.skipBackupBeforeMigrate != null) {
      SILO_SKIP_BACKUP_BEFORE_MIGRATE = lib.boolToString cfg.settings.runtime.skipBackupBeforeMigrate;
    }
    // lib.optionalAttrs (cfg.settings.runtime.debugBlockRate != null) {
      SILO_DEBUG_BLOCK_RATE = toString cfg.settings.runtime.debugBlockRate;
    }
    // lib.optionalAttrs (cfg.settings.runtime.debugMutexFraction != null) {
      SILO_DEBUG_MUTEX_FRACTION = toString cfg.settings.runtime.debugMutexFraction;
    }
    // lib.optionalAttrs (cfg.settings.runtime.sandboxQuiet != null) {
      SILO_SANDBOX_QUIET = lib.boolToString cfg.settings.runtime.sandboxQuiet;
    }
    // cfg.extraEnvironment;
in
{
  options.services.silo = {
    enable = lib.mkEnableOption "Silo media server";

    package = lib.mkPackageOption pkgs "silo-server" { };

    mode = lib.mkOption {
      type = lib.types.enum [
        "integrated"
        "api"
        "transcode"
        "proxy"
      ];
      default = "integrated";
      description = ''
        Server operating mode: `integrated` (all-in-one server), `api` (API node),
        `transcode` (worker node), or `proxy` (edge proxy node).
      '';
    };

    user = lib.mkOption {
      type = lib.types.str;
      default = "silo";
      description = "User account under which Silo runs.";
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "silo";
      description = "Group under which Silo runs.";
    };

    stateDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/lib/silo";
      description = "Directory holding Silo persistent state, artwork, and plugin cache.";
    };

    transcodeDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/cache/silo/transcode";
      description = "Directory for ephemeral transcode segments and live TV buffers.";
    };

    downloadArtifactDir = lib.mkOption {
      type = lib.types.path;
      default = "/var/cache/silo/download-artifacts";
      description = "Directory for prepared download artifacts.";
    };

    mediaDirs = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      example = [ "/srv/media" ];
      description = "Media library directories exposed read-only to the Silo systemd unit.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "Primary HTTP listen port.";
    };

    jellyfinPort = lib.mkOption {
      type = lib.types.port;
      default = 8096;
      description = "Jellyfin/Emby compatibility listener port.";
    };

    audiobookshelfPort = lib.mkOption {
      type = lib.types.port;
      default = 13378;
      description = "Audiobookshelf compatibility listener port.";
    };

    directUdpPort = lib.mkOption {
      type = lib.types.port;
      default = 8094;
      description = "UDP port advertised for direct connections.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open Silo TCP/UDP ports in the firewall.";
    };

    secretKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/secrets/silo-secret-key";
      description = ''
        Path to a file containing the master encryption key (at least 32 characters).
        Required for `integrated` and `api` modes. Back this up separately from database dumps.
      '';
    };

    coreUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://silo.example.com";
      description = "URL of the main Silo server. Required for `transcode` and `proxy` modes.";
    };

    nodeKeyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/secrets/silo-node-key";
      description = "Path to a file containing the node key issued by the main server.";
    };

    configFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to a JSON or YAML deployment document (`SILO_CONFIG_FILE`).";
    };

    transcodeNodesFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to a YAML or JSON file declaring transcode nodes (`SILO_TRANSCODE_NODES_FILE`).";
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional systemd EnvironmentFile for additional or secret environment variables.";
    };

    database = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = isApiMode;
        defaultText = lib.literalExpression ''config.services.silo.mode == "integrated" || config.services.silo.mode == "api"'';
        description = "Provision a local PostgreSQL 18 database with the pgvector extension.";
      };

      name = lib.mkOption {
        type = lib.types.str;
        default = "silo";
        description = "PostgreSQL database name when `createLocally` is enabled.";
      };

      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External PostgreSQL connection URL (avoid putting passwords here; prefer `urlFile`).";
      };

      urlFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to a file containing `DATABASE_URL`.";
      };
    };

    redis = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Provision a local Redis instance for Silo (needed for Watch Party rooms and shared paging).";
      };

      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External Redis connection URL.";
      };

      urlFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to a file containing `REDIS_URL`.";
      };
    };

    meilisearch = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable a local Meilisearch service. Note: Meilisearch refuses to open data written by
          another major/minor version; pin or upgrade Meilisearch carefully.
        '';
      };

      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "External Meilisearch URL.";
      };

      apiKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Path to a file containing the Meilisearch API key.";
      };

      index = lib.mkOption {
        type = lib.types.str;
        default = "silo_media_items";
        description = "Meilisearch index name.";
      };
    };

    hardwareAcceleration = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable GPU hardware acceleration access for transcoding.";
      };

      type = lib.mkOption {
        type = lib.types.enum [
          "none"
          "vaapi"
          "qsv"
          "cuda"
          "videotoolbox"
        ];
        default = "vaapi";
        description = "Hardware acceleration backend (`SILO_HW_ACCEL`).";
      };

      device = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "/dev/dri/renderD128";
        description = "Device path passed to `SILO_HW_DEVICE`.";
      };
    };

    settings = {
      serverName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Cluster display name (`SILO_SERVER_NAME`).";
      };
      publicUrl = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Public URL of the Silo server (`SILO_PUBLIC_URL`).";
      };
      localUrl = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Local LAN URL of the Silo server (`SILO_LOCAL_URL`).";
      };
      webMediaUrl = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Base URL for web media delivery (`SILO_WEB_MEDIA_URL`).";
      };
      logLevel = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "debug"
            "info"
            "warn"
            "error"
          ]
        );
        default = null;
        description = "Server log level (`SILO_LOG_LEVEL`).";
      };
      logFormat = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "json"
            "text"
          ]
        );
        default = null;
        description = "Server log format (`SILO_LOG_FORMAT`).";
      };
      trustedProxies = lib.mkOption {
        type = lib.types.nullOr (lib.types.listOf lib.types.str);
        default = null;
        example = [
          "127.0.0.0/8"
          "::1/128"
        ];
        description = "Trusted reverse-proxy CIDRs (`SILO_TRUSTED_PROXIES`).";
      };
      signupEnabled = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Allow self-service signups (`SILO_SIGNUP_ENABLED`).";
      };
      jellyfinEnabled = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Enable Jellyfin/Emby compatibility API (`SILO_JELLYFIN_ENABLED`).";
      };
      audiobookshelfEnabled = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Enable Audiobookshelf compatibility API (`SILO_AUDIOBOOKSHELF_ENABLED`).";
      };
      syncEnabled = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Enable Silo Sync enrollment (`SILO_SYNC_ENABLED`).";
      };
      lanDiscovery = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Enable LAN discovery (`SILO_LAN_DISCOVERY`).";
      };
      dialogueEnabled = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Enable subtitle dialogue processing (`SILO_DIALOGUE_ENABLED`).";
      };
      metricsListen = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "127.0.0.1:9091";
        description = "Prometheus metrics listener address (`SILO_METRICS_LISTEN`).";
      };
      debugListen = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "127.0.0.1:6060";
        description = "Local pprof listener address (`SILO_DEBUG_LISTEN`).";
      };
      backup = {
        enabled = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Enable scheduled backups (`SILO_BACKUP_ENABLED`).";
        };
        beforeUpgrade = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Run a database backup before migrations (`SILO_BACKUP_BEFORE_UPGRADE`).";
        };
        time = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "04:00";
          description = "Daily backup time HH:MM (`SILO_BACKUP_TIME`).";
        };
        keep = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Number of backups to retain (`SILO_BACKUP_KEEP`).";
        };
        includeSubtitles = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Include subtitles in backups (`SILO_BACKUP_INCLUDE_SUBTITLES`).";
        };
        includeIntroFingerprints = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Include intro fingerprints in backups (`SILO_BACKUP_INCLUDE_INTRO_FINGERPRINTS`).";
        };
      };

      jellyfinPublicUrl = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Public URL advertised by the Jellyfin compatibility listener (`SILO_JELLYFIN_PUBLIC_URL`).";
      };
      jellyfinServerName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Server name advertised by the Jellyfin compatibility listener (`SILO_JELLYFIN_SERVER_NAME`).";
      };

      smtp = {
        enabled = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Enable outgoing SMTP email (`SILO_SMTP_ENABLED`).";
        };
        host = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "SMTP server hostname (`SILO_SMTP_HOST`).";
        };
        port = lib.mkOption {
          type = lib.types.nullOr lib.types.port;
          default = null;
          example = 587;
          description = "SMTP server port (`SILO_SMTP_PORT`).";
        };
        security = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.enum [
              "none"
              "starttls"
              "tls"
            ]
          );
          default = null;
          description = "SMTP transport security mode (`SILO_SMTP_SECURITY`).";
        };
        user = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "SMTP username (`SILO_SMTP_USER`).";
        };
        passwordFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Path to a file containing the SMTP password (`SILO_SMTP_PASSWORD_FILE`).";
        };
        fromAddress = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Sender email address (`SILO_SMTP_FROM_ADDRESS`).";
        };
        fromName = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Sender display name (`SILO_SMTP_FROM_NAME`).";
        };
      };

      discord = {
        clientId = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Discord OAuth client ID (`SILO_DISCORD_CLIENT_ID`).";
        };
        clientSecretFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Path to a file containing the Discord client secret (`SILO_DISCORD_CLIENT_SECRET_FILE`).";
        };
        botTokenFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Path to a file containing the Discord bot token (`SILO_DISCORD_BOT_TOKEN_FILE`).";
        };
      };

      storage = {
        artworkStorage = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.enum [
              "auto"
              "local"
              "s3"
            ]
          );
          default = null;
          description = "Artwork storage backend (`SILO_ARTWORK_STORAGE`).";
        };

        public = {
          endpoint = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 endpoint (`SILO_S3_PUBLIC_ENDPOINT`).";
          };
          readEndpoint = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 read endpoint (`SILO_S3_PUBLIC_READ_ENDPOINT`).";
          };
          region = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 region (`SILO_S3_PUBLIC_REGION`).";
          };
          bucket = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 bucket name (`SILO_S3_PUBLIC_BUCKET`).";
          };
          keyPrefix = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 key prefix (`SILO_S3_PUBLIC_KEY_PREFIX`).";
          };
          pathStyle = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Use path-style addressing for public S3 (`SILO_S3_PUBLIC_PATH_STYLE`).";
          };
          accessKey = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 access key ID (`SILO_S3_PUBLIC_ACCESS_KEY`).";
          };
          secretKeyFile = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = "Path to a file containing the public S3 secret key (`SILO_S3_PUBLIC_SECRET_KEY_FILE`).";
          };
          urlAuth = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Public S3 URL authentication mode, e.g. `cloudflare_token` (`SILO_S3_PUBLIC_URL_AUTH`).";
          };
          tokenSecretFile = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = "Path to a file containing the public S3 token secret (`SILO_S3_PUBLIC_TOKEN_SECRET_FILE`).";
          };
          tokenParam = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Query parameter name for public S3 token auth (`SILO_S3_PUBLIC_TOKEN_PARAM`).";
          };
          tokenTtl = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.unsigned;
            default = null;
            description = "TTL in seconds for public S3 token auth (`SILO_S3_PUBLIC_TOKEN_TTL`).";
          };
        };

        private = {
          endpoint = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Private S3 endpoint (`SILO_S3_PRIVATE_ENDPOINT`).";
          };
          region = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Private S3 region (`SILO_S3_PRIVATE_REGION`).";
          };
          bucket = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Private S3 bucket name (`SILO_S3_PRIVATE_BUCKET`).";
          };
          keyPrefix = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Private S3 key prefix (`SILO_S3_PRIVATE_KEY_PREFIX`).";
          };
          pathStyle = lib.mkOption {
            type = lib.types.nullOr lib.types.bool;
            default = null;
            description = "Use path-style addressing for private S3 (`SILO_S3_PRIVATE_PATH_STYLE`).";
          };
          accessKey = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Private S3 access key ID (`SILO_S3_PRIVATE_ACCESS_KEY`).";
          };
          secretKeyFile = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = "Path to a file containing the private S3 secret key (`SILO_S3_PRIVATE_SECRET_KEY_FILE`).";
          };
        };
      };

      metadata = {
        tmdbApiKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Path to a file containing the TMDB API key (`SILO_TMDB_API_KEY_FILE`).";
        };
        mdblistApiKeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Path to a file containing the MDBList API key (`SILO_MDBLIST_API_KEY_FILE`).";
        };
      };

      recommendations = {
        enabled = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Enable embedding-based recommendations (`SILO_RECOMMENDATIONS_ENABLED`).";
        };
        provider = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Connected AI provider ID serving embeddings (`SILO_RECOMMENDATIONS_PROVIDER`).";
        };
        model = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Embedding model identifier (`SILO_RECOMMENDATIONS_MODEL`).";
        };
      };

      playback = {
        ffmpegPath = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Override path to ffmpeg binary (`SILO_FFMPEG_PATH`).";
        };
        transcodeEnabled = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Enable media transcoding (`SILO_TRANSCODE_ENABLED`).";
        };
        downloadArtifactMaxBytes = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Storage budget in bytes for prepared downloads (`SILO_DOWNLOAD_ARTIFACT_MAX_BYTES`; 0 = unlimited).";
        };
      };

      scanner = {
        realtimeMonitoring = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Enable real-time filesystem watching (`SILO_SCANNER_REALTIME_MONITORING`).";
        };
        workers = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Per-process scanner worker count (`SILO_SCANNER_WORKERS`).";
        };
      };

      matcher = {
        workers = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Per-process metadata matcher worker count (`SILO_MATCHER_WORKERS`).";
        };
      };

      database = {
        maxConnections = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Per-process PostgreSQL connection pool size (`SILO_DB_MAX_CONNECTIONS`).";
        };
        userDbPoolMaxOpen = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          description = "Per-process user DB pool max open connections (`SILO_USERDB_POOL_MAX_OPEN`).";
        };
      };

      node = {
        name = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Node name advertised to the cluster (`SILO_NODE_NAME`).";
        };
        url = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Advertised URL of this node (`SILO_NODE_URL`).";
        };
        group = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Placement group name for this node (`SILO_NODE_GROUP`).";
        };
        sourceAccess = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "local";
          description = "Source media access mode for transcode nodes (`SILO_NODE_SOURCE_ACCESS`).";
        };
        maxTranscodes = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Maximum concurrent transcodes on a transcode node (`SILO_NODE_MAX_TRANSCODES`; 0 = unlimited).";
        };
        maxStreams = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Maximum concurrent streams on a proxy node (`SILO_NODE_MAX_STREAMS`; 0 = unlimited).";
        };
        maxBandwidthKbps = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Maximum bandwidth cap in Kbps on a proxy node (`SILO_NODE_MAX_BANDWIDTH_KBPS`; 0 = unlimited).";
        };
        downloadArtifactDir = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = "Prepared download artifact directory override for transcode nodes (`SILO_NODE_DOWNLOAD_ARTIFACT_DIR`).";
        };
        downloadArtifactMaxBytes = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Prepared download budget in bytes for transcode nodes (`SILO_NODE_DOWNLOAD_ARTIFACT_MAX_BYTES`; 0 = unlimited).";
        };
        hwAccel = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.enum [
              "none"
              "vaapi"
              "qsv"
              "cuda"
              "videotoolbox"
            ]
          );
          default = null;
          description = "Explicit hardware acceleration override for transcode nodes (`SILO_NODE_HW_ACCEL`).";
        };
        hwDevice = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Explicit hardware device path override for transcode nodes (`SILO_NODE_HW_DEVICE`).";
        };
      };

      network = {
        tcpCongestion = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.enum [
              "bbr"
              "off"
            ]
          );
          default = null;
          description = "TCP congestion control override (`SILO_NET_TCP_CONGESTION`).";
        };
        tcpSendBuffer = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "off";
          description = "TCP send buffer size or `off` (`SILO_NET_TCP_SEND_BUFFER`).";
        };
        peerUrl = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Direct peer URL for multi-replica live TV (`SILO_PEER_URL`).";
        };
      };

      runtime = {
        goMemLimit = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "2GiB";
          description = "Go heap memory limit or `off` (`GOMEMLIMIT`).";
        };
        goGC = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          example = 100;
          description = "Go GC target percentage (`GOGC`).";
        };
        migrateTimeout = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "60m";
          description = "Database migration timeout (`SILO_MIGRATE_TIMEOUT`).";
        };
        migrationWait = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "60m";
          description = "Time to wait for another replica to finish migrating (`SILO_MIGRATION_WAIT`).";
        };
        skipBackupBeforeMigrate = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Skip pre-migration backup on startup (`SILO_SKIP_BACKUP_BEFORE_MIGRATE`).";
        };
        debugBlockRate = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Block profiling sample rate in ns (`SILO_DEBUG_BLOCK_RATE`).";
        };
        debugMutexFraction = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.unsigned;
          default = null;
          description = "Mutex profiling sample fraction (`SILO_DEBUG_MUTEX_FRACTION`).";
        };
        sandboxQuiet = lib.mkOption {
          type = lib.types.nullOr lib.types.bool;
          default = null;
          description = "Silence plugin sandbox warning messages (`SILO_SANDBOX_QUIET`).";
        };
      };
    };

    extraEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Additional environment variables passed directly to Silo (see internal/config/env_settings.go).";
    };

    pluginProvisioning = {
      enable = lib.mkEnableOption "declarative plugin installation and configuration via the Silo admin API (supports official and third-party plugins)";

      adminTokenFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        example = "/run/secrets/silo-admin-token";
        description = ''
          Path to a file containing an administrator API bearer token.
          Used at runtime by the `silo-plugin-provision` oneshot systemd unit.
        '';
      };

      includeApprovedCommunityPlugins = lib.mkOption {
        type = lib.types.nullOr lib.types.bool;
        default = null;
        description = "Set `include_approved_community_plugins` via `/api/v2/admin/plugins/catalog-settings`.";
      };

      repositories = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              url = lib.mkOption {
                type = lib.types.str;
                description = "Plugin catalog repository URL.";
              };
              displayName = lib.mkOption {
                type = lib.types.str;
                description = "Human-readable repository name.";
              };
              enabled = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Whether the repository is enabled.";
              };
            };
          }
        );
        default = [ ];
        description = "Additional third-party plugin repositories to register idempotently.";
      };

      plugins = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule {
            options = {
              archive = lib.mkOption {
                type = lib.types.nullOr lib.types.path;
                default = null;
                description = "Local plugin zip archive or binary (e.g. a Nix derivation output) uploaded via `/api/v2/admin/plugins/uploads`.";
              };
              archiveUrl = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Direct HTTP(S) archive URL installed via `/api/v2/admin/plugins/installations`.";
              };
              repository = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Repository URL (matching an existing or declared repository) to install this plugin from.";
              };
              version = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Optional plugin version to install/pin.";
              };
              enabled = lib.mkOption {
                type = lib.types.nullOr lib.types.bool;
                default = null;
                description = "Enable or disable this plugin installation.";
              };
              updatePolicy = lib.mkOption {
                type = lib.types.nullOr (
                  lib.types.enum [
                    "auto"
                    "notify"
                    "off"
                    "manual"
                  ]
                );
                default = null;
                description = "Update policy passed to `PUT /api/v2/admin/plugins/installations/{id}`.";
              };
              config = lib.mkOption {
                type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
                default = { };
                description = "Global plugin configuration entries keyed by manifest `global_config_schema` name.";
              };
              secretFiles = lib.mkOption {
                type = lib.types.attrsOf (lib.types.attrsOf lib.types.path);
                default = { };
                description = ''
                  Secret fields read from files at runtime and merged into `config` entries
                  before calling `PUT /api/v2/admin/plugins/installations/{id}/config`.
                  Secrets are never written to the Nix store.
                '';
              };
              authBinding = lib.mkOption {
                type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
                default = null;
                description = "Payload passed to `PUT /api/v2/admin/plugins/installations/{id}/auth-binding`.";
              };
              taskBindings = lib.mkOption {
                type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
                default = { };
                description = "Scheduled task bindings keyed by `capability_id`.";
              };
            };
          }
        );
        default = { };
        description = "Plugins (official or third-party) to install and configure via the admin API.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !prov.enable || isApiMode;
        message = "services.silo.pluginProvisioning.enable requires mode 'integrated' or 'api'.";
      }
      {
        assertion = !prov.enable || prov.adminTokenFile != null;
        message = "services.silo.pluginProvisioning.adminTokenFile must be set when pluginProvisioning.enable is true.";
      }
    ]
    ++ lib.mapAttrsToList (pid: p: {
      assertion =
        (lib.count (x: x != null) [
          p.archive
          p.archiveUrl
          p.repository
        ]) <= 1;
      message = "services.silo.pluginProvisioning.plugins.${pid}: set at most one of 'archive', 'archiveUrl', or 'repository'.";
    }) prov.plugins
    ++ [
      {
        assertion = !isApiMode || cfg.secretKeyFile != null;
        message = "services.silo.secretKeyFile must be set when mode is '${cfg.mode}'.";
      }
      {
        assertion = !isNodeMode || (cfg.coreUrl != null && cfg.nodeKeyFile != null);
        message = "services.silo.coreUrl and services.silo.nodeKeyFile must be set when mode is '${cfg.mode}'.";
      }
      {
        assertion = !(cfg.database.url != null && cfg.database.urlFile != null);
        message = "services.silo.database.url and services.silo.database.urlFile are mutually exclusive.";
      }
      {
        assertion = !(cfg.redis.url != null && cfg.redis.urlFile != null);
        message = "services.silo.redis.url and services.silo.redis.urlFile are mutually exclusive.";
      }
      {
        assertion = !(cfg.hardwareAcceleration.enable && cfg.hardwareAcceleration.type == "none");
        message = "services.silo.hardwareAcceleration.type cannot be 'none' when hardwareAcceleration.enable is true.";
      }
    ];

    users.users.${cfg.user} = lib.mkIf (cfg.user == "silo") {
      isSystemUser = true;
      group = cfg.group;
      home = cfg.stateDir;
      createHome = true;
    };

    users.groups.${cfg.group} = lib.mkIf (cfg.group == "silo") { };

    services.postgresql = lib.mkIf cfg.database.createLocally {
      enable = true;
      package = pkgs.postgresql_18;
      extensions = ps: [ ps.pgvector ];
      ensureDatabases = [ cfg.database.name ];
      ensureUsers = [
        {
          name = cfg.user;
          ensureDBOwnership = true;
        }
      ];
    };

    services.redis.servers.silo = lib.mkIf cfg.redis.createLocally {
      enable = true;
      user = cfg.user;
      port = 0;
    };

    services.meilisearch = lib.mkIf cfg.meilisearch.createLocally {
      enable = true;
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts =
        [ cfg.port ]
        ++ lib.optionals (isApiMode && (cfg.settings.jellyfinEnabled != false)) [ cfg.jellyfinPort ]
        ++ lib.optionals (isApiMode && (cfg.settings.audiobookshelfEnabled == true)) [
          cfg.audiobookshelfPort
        ];
      allowedUDPPorts = [ cfg.directUdpPort ];
    };

    systemd.services.silo = {
      description = "Silo media server (${cfg.mode} mode)";
      wantedBy = [ "multi-user.target" ];
      after =
        [ "network-online.target" ]
        ++ lib.optional cfg.database.createLocally "postgresql.service"
        ++ lib.optional cfg.redis.createLocally "redis-silo.service"
        ++ lib.optional cfg.meilisearch.createLocally "meilisearch.service";
      wants = [ "network-online.target" ];
      requires =
        lib.optional cfg.database.createLocally "postgresql.service"
        ++ lib.optional cfg.redis.createLocally "redis-silo.service";

      environment = envSettings;

      serviceConfig = {
        Type = "simple";
        User = cfg.user;
        Group = cfg.group;
        ExecStart = lib.getExe cfg.package;
        Restart = "on-failure";
        RestartSec = 5;

        # Match upstream migration and node drain budgets.
        TimeoutStartSec = "20min";
        TimeoutStopSec = if cfg.mode == "transcode" then "11min" else "2min";

        StateDirectory = lib.mkIf (cfg.stateDir == "/var/lib/silo") [
          "silo"
          "silo/artwork"
          "silo/plugins"
        ];
        CacheDirectory = lib.mkIf (
          cfg.transcodeDir == "/var/cache/silo/transcode"
          && cfg.downloadArtifactDir == "/var/cache/silo/download-artifacts"
        ) [
          "silo"
          "silo/transcode"
          "silo/download-artifacts"
        ];
        EnvironmentFile = lib.mkIf (cfg.environmentFile != null) cfg.environmentFile;

        # Hardware acceleration access
        SupplementaryGroups = lib.optionals cfg.hardwareAcceleration.enable [
          "video"
          "render"
        ];
        DeviceAllow = lib.optionals (cfg.hardwareAcceleration.enable && cfg.hardwareAcceleration.device != null) [
          "${cfg.hardwareAcceleration.device} rw"
        ];

        # Hardening
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        ReadOnlyPaths = cfg.mediaDirs;
        ReadWritePaths = [
          cfg.stateDir
          cfg.transcodeDir
          cfg.downloadArtifactDir
        ];
      };
    };

    systemd.services.silo-plugin-provision = lib.mkIf prov.enable {
      description = "Provision Silo plugins via admin API";
      wantedBy = [ "multi-user.target" ];
      after = [ "silo.service" ];
      wants = [ "silo.service" ];
      partOf = [ "silo.service" ];

      environment = {
        SILO_PROVISION_SPEC = pluginProvisionSpec;
        SILO_ADMIN_TOKEN_FILE = prov.adminTokenFile;
      };

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pluginProvisionScript;
        TimeoutStartSec = "21min";

        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        RestrictSUIDSGID = true;
      };
    };
  };
}
