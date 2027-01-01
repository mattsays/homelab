# Wallos: self-hosted subscription tracker with Kanidm OIDC and ntfy reminders.
#
# Runs as the pinned upstream OCI image via Podman. The SQLite database and
# uploaded logos live under /var/lib/wallos so nightly PBS root snapshots cover
# them directly.
{ config, pkgs, ... }:
let
  b2SyncScript = pkgs.writeScript "wallos-b2-sync" ''
    #!${pkgs.python3}/bin/python3
    import base64
    import datetime
    import json
    import os
    import sqlite3
    import sys
    import urllib.request

    DB_PATH = "/var/lib/wallos/db/wallos.db"
    FREE_GB = 10.0
    USD_PER_GB_MONTH = 0.006  # Backblaze B2: $6 / TB / month (decimal GB)
    VAT_MULTIPLIER = 1.22     # 22% Italian VAT


    def b2_post(url, auth_token, payload):
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers={
                "Authorization": auth_token,
                "Content-Type": "application/json",
            },
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.loads(resp.read().decode("utf-8"))


    def fmt_size(num_bytes):
        gb = num_bytes / 1_000_000_000
        if gb >= 0.1:
            return f"{gb:.2f} GB"
        mb = num_bytes / 1_000_000
        return f"{mb:.1f} MB"


    def main():
        if not os.path.exists(DB_PATH):
            print("wallos-b2-sync: wallos.db does not exist yet, skipping")
            return

        key_id = os.environ["B2_KEY_ID"].strip()
        app_key = os.environ["B2_APP_KEY"].strip()

        basic = base64.b64encode(f"{key_id}:{app_key}".encode("utf-8")).decode("ascii")
        auth_req = urllib.request.Request(
            "https://api.backblazeb2.com/b2api/v2/b2_authorize_account",
            headers={"Authorization": f"Basic {basic}"},
            method="GET",
        )
        with urllib.request.urlopen(auth_req, timeout=30) as resp:
            auth = json.loads(resp.read().decode("utf-8"))

        api_url = auth["apiUrl"]
        auth_token = auth["authorizationToken"]
        account_id = auth["accountId"]

        buckets = b2_post(
            f"{api_url}/b2api/v2/b2_list_buckets",
            auth_token,
            {"accountId": account_id},
        ).get("buckets", [])

        per_bucket = []
        total_bytes = 0
        for bucket in buckets:
            bucket_bytes = 0
            start_name = None
            start_id = None
            while True:
                body = {"bucketId": bucket["bucketId"], "maxFileCount": 10000}
                if start_name is not None:
                    body["startFileName"] = start_name
                if start_id is not None:
                    body["startFileId"] = start_id
                page = b2_post(f"{api_url}/b2api/v2/b2_list_file_versions", auth_token, body)
                for f in page.get("files", []):
                    if f.get("action") == "upload":
                        bucket_bytes += int(f.get("contentLength") or 0)
                start_name = page.get("nextFileName")
                start_id = page.get("nextFileId")
                if not start_name:
                    break
            per_bucket.append((bucket["bucketName"], bucket_bytes))
            total_bytes += bucket_bytes

        per_bucket.sort(key=lambda x: x[1], reverse=True)
        total_gb = total_bytes / 1_000_000_000
        billable_gb = max(0.0, total_gb - FREE_GB)
        net_usd = billable_gb * USD_PER_GB_MONTH
        gross_usd = round(net_usd * VAT_MULTIPLIER, 2)

        today = datetime.date.today().isoformat()
        breakdown = ", ".join(f"{name} {fmt_size(sz)}" for name, sz in per_bucket if sz > 0)
        notes = (
            f"Auto-aggiornato da Backblaze B2 ({today}): "
            f"{total_gb:.2f} GB totali su {len(per_bucket)} bucket ({breakdown}). "
            f"{billable_gb:.2f} GB fatturabili @ $6/TB/mese + IVA 22% = ''${gross_usd:.2f}/mese."
        )

        conn = sqlite3.connect(DB_PATH, timeout=30)
        try:
            cur = conn.execute(
                "UPDATE subscriptions SET price = ?, notes = ? WHERE lower(name) LIKE '%backblaze%'",
                (gross_usd, notes),
            )
            conn.commit()
            print(
                f"wallos-b2-sync: updated {cur.rowcount} row(s) -> "
                f"{total_gb:.2f} GB across {len(per_bucket)} buckets = ''${gross_usd:.2f}/month (incl. 22% VAT)"
            )
        finally:
            conn.close()


    if __name__ == "__main__":
        try:
            main()
        except Exception as exc:
            print(f"wallos-b2-sync: {exc}", file=sys.stderr)
            sys.exit(1)
  '';
in
{
  # Match Alpine www-data (uid/gid 82) inside the bellamy/wallos image so the
  # host-side B2 cost sync job writes to wallos.db with identical ownership.
  users.groups.wallos.gid = 82;
  users.users.wallos = {
    isSystemUser = true;
    uid = 82;
    group = "wallos";
  };

  virtualisation.oci-containers = {
    backend = "podman";

    containers.wallos = {
      image = "docker.io/bellamy/wallos:6.3.0";
      ports = [ "8282:80" ];
      environmentFiles = [ config.sops.templates."wallos.env".path ];

      environment = {
        TZ = "Europe/Rome";

        # Allow Wallos to reach internal LAN/proxy endpoints for Kanidm OIDC
        # discovery/token exchange and ntfy renewal notifications.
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
    "d /var/lib/wallos/db 0755 wallos wallos -"
    "d /var/lib/wallos/logos 0755 wallos wallos -"
  ];

  sops.secrets."wallos_oidc_secret" = {
    sopsFile = ./secrets.yaml;
    key = "oidc_client_secret";
  };

  sops.secrets."b2_key_id" = {
    sopsFile = ./secrets.yaml;
    key = "b2_key_id";
  };

  sops.secrets."b2_app_key" = {
    sopsFile = ./secrets.yaml;
    key = "b2_app_key";
  };

  sops.templates."wallos.env" = {
    content = "OIDC_CLIENT_SECRET=${config.sops.placeholder."wallos_oidc_secret"}\n";
    mode = "0400";
    restartUnits = [ "podman-wallos.service" ];
  };

  sops.templates."wallos-b2.env" = {
    content = ''
      B2_KEY_ID=${config.sops.placeholder."b2_key_id"}
      B2_APP_KEY=${config.sops.placeholder."b2_app_key"}
    '';
    mode = "0400";
  };

  # Daily job that reads total stored bytes across all Backblaze B2 buckets
  # using a dedicated read-only Application Key and updates the Backblaze B2
  # monthly cost (incl. 22% VAT) in Wallos's SQLite database.
  systemd.services.wallos-b2-sync = {
    description = "Sync Backblaze B2 monthly storage cost into Wallos";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "wallos";
      Group = "wallos";
      EnvironmentFile = config.sops.templates."wallos-b2.env".path;
      ExecStart = b2SyncScript;
    };
  };

  systemd.timers.wallos-b2-sync = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      # Runs after the nightly restic backups (00:00–03:30) finish.
      OnCalendar = "*-*-* 05:00:00";
      RandomizedDelaySec = "15m";
      Persistent = true;
    };
  };

  networking.firewall.allowedTCPPorts = [ 8282 ];
}
