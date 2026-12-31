# sing-box: both halves of the public 443.
#
# TCP is VLESS with REALITY (XTLS Vision), UDP is Hysteria 2. Two protocols,
# one process: they cannot collide, the DNAT matches on the protocol and the
# inbounds are separate listeners.
#
# Caddy is not in the path for either. REALITY has no certificate at all — it
# borrows the TLS session of the site in `handshake` — and Hysteria 2 presents
# its own, on the name clients dial (ddns.puccia.org, the public A record of the
# line), the same way the proxy and Kanidm get theirs.
#
# The public side is not in the flake: 443 (TCP and UDP) on 192.168.1.87 is
# DNATed to this container by the Proxmox node's /etc/iptables/rules.v4.
{ config, lib, ... }:
let
  cert = "ddns.puccia.org";
  topology = import (../.. + "/topology.nix");
  guestUser = "guest-silo";
in
{
  services.sing-box = {
    enable = true;

    settings = {
      log.level = "warn";

      inbounds = [
        # The TCP half. The UUID, the private key and the short id are the
        # credentials the clients already have (the public key appears as pbk):
        # change them and every client has to be reconfigured.
        {
          type = "vless";
          tag = "vless-in";
          listen = "0.0.0.0";
          listen_port = 443;

          users = [
            {
              name = "mattia";
              uuid = {
                _secret = config.sops.secrets."vless_uuid".path;
              };
              flow = "xtls-rprx-vision";
            }
            {
              name = guestUser;
              uuid = {
                _secret = config.sops.secrets."guest_silo_vless_uuid".path;
              };
              flow = "xtls-rprx-vision";
            }
          ];

          tls = {
            enabled = true;
            server_name = "www.cloudflare.com";
            reality = {
              enabled = true;
              # The site REALITY borrows the handshake from, and the same one
              # a client that does not speak REALITY ends up talking to.
              handshake = {
                server = "www.cloudflare.com";
                server_port = 443;
              };
              private_key = {
                _secret = config.sops.secrets."reality_private_key".path;
              };
              short_id = [ "6ba85179e30d4fc2" ];
            };
          };
        }

        # The UDP half.
        {
          type = "hysteria2";
          tag = "hy2-in";
          listen = "0.0.0.0";
          listen_port = 443;

          users = [
            {
              name = "mattia";
              # The password the clients are configured with. The module
              # substitutes the file at start-up: it never reaches the store.
              password = {
                _secret = config.sops.secrets."hysteria2_password".path;
              };
            }
            {
              name = guestUser;
              password = {
                _secret = config.sops.secrets."guest_silo_hy2_password".path;
              };
            }
          ];

          # Salamander wraps the QUIC packets in random-looking bytes, so a
          # middlebox that fingerprints the Hysteria handshake has nothing to
          # match. Clients must be given the same password, or they are
          # silently dropped before authentication.
          obfs = {
            type = "salamander";
            password = {
              _secret = config.sops.secrets."hysteria2_obfs_password".path;
            };
          };

          tls = {
            enabled = true;
            server_name = cert;
            certificate_path = "/var/lib/acme/${cert}/fullchain.pem";
            key_path = "/var/lib/acme/${cert}/key.pem";
          };
        }
      ];

      # Everything leaves from the lab, which is what makes the *.puccia.org
      # names resolve: base.nix points systemd-resolved at dnsmasq, and the
      # answer is the internal address.
      outbounds = [ { type = "direct"; tag = "direct"; } ];
      route = {
        rules = [
          # Restrict guest-silo strictly to Silo (playarr).
          #
          # player.puccia.org resolves via dnsmasq to Caddy (10.0.46.201), so
          # match by domain — do NOT allow 10.0.46.201/32 as an IP or the
          # guest could reach every other vhost behind Caddy.
          {
            action = "sniff";
          }
          {
            auth_user = [ guestUser ];
            domain = [ topology.hosts.playarr.domain ];
            port = [
              80
              443
            ];
            outbound = "direct";
          }
          {
            auth_user = [ guestUser ];
            ip_cidr = [ "${topology.hosts.playarr.ip}/32" ];
            port = [ 8080 ];
            outbound = "direct";
          }
          {
            auth_user = [ guestUser ];
            action = "reject";
          }
        ];
        final = "direct";
      };
    };
  };

  # The module runs sing-box as an unprivileged user: 443 — on both protocols —
  # needs this one bit, and the package ships no unit to declare it.
  systemd.services.sing-box = {
    serviceConfig = {
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
    };

    # The certificate is a prerequisite, not something to race: without the
    # file the listener dies at start and systemd restarts it in a loop.
    wants = [
      "acme-${cert}.service"
      "acme-order-renew-${cert}.service"
    ];
    after = [
      "acme-${cert}.service"
      "acme-order-renew-${cert}.service"
    ];
  };

  networking.firewall.allowedTCPPorts = [ 443 ];
  networking.firewall.allowedUDPPorts = [ 443 ];

  security.acme = {
    acceptTerms = true;
    defaults.email = "certs@puccia.org";
    certs.${cert} = {
      domain = cert;
      dnsProvider = "cloudflare";
      environmentFile = "/var/lib/acme/cloudflare.env";
      # sing-box runs as this user and must be able to read key.pem.
      group = "sing-box";
      # lego discovers the zone through the SOA, and inside the lab that
      # question reaches dnsmasq, which is authoritative for puccia.org but
      # has no SOA. Ask Cloudflare's resolver instead; the bind mount below
      # makes it the resolver for the whole unit.
      dnsResolver = "1.1.1.1:53";
      # The authoritative check stays on, unlike Kanidm: Cloudflare needs a
      # good twenty seconds between the API call and the record being served,
      # and with the check disabled lego hands the order to Let's Encrypt
      # immediately — which answers NXDOMAIN. The check queries the zone's NS
      # through the resolver above, so it sees the real Cloudflare servers.
      # dnsAuthoritativePropagationCheck = false;
      # The listener reads the two files once, at start.
      reloadServices = [ "sing-box.service" ];
    };
  };

  sops.secrets."cloudflare_acme" = {
    sopsFile = ./secrets.yaml;
    key = "cloudflare_acme";
  };

  sops.secrets."hysteria2_password" = {
    sopsFile = ./secrets.yaml;
    key = "hysteria2_password";
  };

  sops.secrets."hysteria2_obfs_password" = {
    sopsFile = ./secrets.yaml;
    key = "hysteria2_obfs_password";
  };

  # REALITY credentials, carried over from the xray container.
  sops.secrets."vless_uuid" = {
    sopsFile = ./secrets.yaml;
    key = "vless_uuid";
  };

  sops.secrets."reality_private_key" = {
    sopsFile = ./secrets.yaml;
    key = "reality_private_key";
  };

  sops.secrets."guest_silo_vless_uuid" = {
    sopsFile = ./secrets.yaml;
    key = "guest_silo_vless_uuid";
  };

  sops.secrets."guest_silo_hy2_password" = {
    sopsFile = ./secrets.yaml;
    key = "guest_silo_hy2_password";
  };

  sops.templates."acme.env" = {
    content = "CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."cloudflare_acme"}\n";
    path = "/var/lib/acme/cloudflare.env";
    owner = "root";
    group = "acme";
    mode = "0440";
    restartUnits = [ "acme-${cert}.service" ];
  };

  # Give the ACME unit a public resolver of its own, instead of changing what
  # the whole lab resolves.
  environment.etc."resolv-lego.conf".text = ''
    nameserver 1.1.1.1
    nameserver 9.9.9.9
  '';

  systemd.services."acme-order-renew-${cert}".serviceConfig.BindReadOnlyPaths = lib.mkAfter [
    "/etc/resolv-lego.conf:/etc/resolv.conf"
  ];
}