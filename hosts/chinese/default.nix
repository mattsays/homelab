# Pinyin Studio — portable offline app served on chinese.puccia.org.
#
# Runs the upstream bin/server-unix.py on 127.0.0.1:5173 so index.html keeps
# the portable meta tag and GET/POST /api/state persist progress atomically to
# /srv/chinese/progressi.json. nginx sits on port 80 in front of it; Caddy
# terminates TLS and forwards here.
{ pkgs, ... }:
{
  users.groups.chinese = { };
  users.users.chinese = {
    isSystemUser = true;
    description = "Pinyin Studio service user";
    group = "chinese";
    home = "/srv/chinese";
  };

  systemd.tmpfiles.rules = [
    "d /srv/chinese 0755 chinese chinese -"
  ];

  systemd.services.pinyin-studio = {
    description = "Pinyin Studio HTTP server and state API";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    unitConfig = {
      ConditionPathExists = "/srv/chinese/dist/index.html";
    };
    serviceConfig = {
      Type = "simple";
      User = "chinese";
      Group = "chinese";
      WorkingDirectory = "/srv/chinese";
      ExecStart = "${pkgs.python3}/bin/python3 /srv/chinese/bin/server-unix.py --port 5173 --no-open";
      Restart = "on-failure";
      RestartSec = 2;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ "/srv/chinese" ];
    };
  };

  services.nginx = {
    enable = true;
    recommendedOptimisation = true;
    clientMaxBodySize = "10m";

    virtualHosts."chinese.puccia.org" = {
      locations."/" = {
        proxyPass = "http://127.0.0.1:5173";
        extraConfig = ''
          proxy_http_version 1.1;
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
        '';
      };
    };
  };

  environment.systemPackages = [ pkgs.rsync ];

  networking.firewall.allowedTCPPorts = [ 80 ];
}
