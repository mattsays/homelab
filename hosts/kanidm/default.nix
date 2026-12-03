# Identity provider for the lab: OIDC (and LDAP, for whoever needs it) in one
# place. It is meant to replace both LLDAP and PocketID, which keep running
# until every client has been re-registered here.
#
# Kanidm serves HTTPS itself; in this container that certificate is self-signed
# and only covers the hop from Caddy, which terminates the wildcard certificate
# for id.puccia.org. The origin/domain must match the public name: WebAuthn and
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

        tls_chain = "/var/lib/kanidm/tls/chain.pem";
        tls_key = "/var/lib/kanidm/tls/key.pem";

        # Caddy forwards the client address; without this every request looks
        # like it came from the proxy.
        http_client_address_info.x-forward-for = [ "10.0.46.201" ];
      };
    };

    provision = {
      enable = true;
      adminPasswordFile = config.sops.secrets."kanidm_admin_pass".path;
      idmAdminPasswordFile = config.sops.secrets."kanidm_idm_admin_pass".path;
    };
  };

  # Generated once and kept in the state directory: the proxy does not verify
  # it, so a self-signed certificate is enough. It has to exist before the unit
  # starts, not in ExecStartPre: the module bind-mounts the two files into the
  # service, and systemd resolves those paths when it sets up the namespace.
  # 3650 days because nothing renews it.
  system.activationScripts.kanidm-tls = {
    deps = [ "users" ];
    text = ''
      install -d -m 0700 -o kanidm -g kanidm /var/lib/kanidm/tls
      if [ ! -s /var/lib/kanidm/tls/chain.pem ]; then
        ${pkgs.openssl}/bin/openssl req -x509 -nodes -newkey ec \
          -pkeyopt ec_paramgen_curve:prime256v1 -days 3650 \
          -subj "/CN=id.puccia.org" \
          -keyout /var/lib/kanidm/tls/key.pem -out /var/lib/kanidm/tls/chain.pem
        chown kanidm:kanidm /var/lib/kanidm/tls/key.pem /var/lib/kanidm/tls/chain.pem
        chmod 0400 /var/lib/kanidm/tls/key.pem /var/lib/kanidm/tls/chain.pem
      fi
    '';
  };

  sops.secrets."kanidm_admin_pass" = {
    sopsFile = ./secrets.yaml;
    key = "admin_password";
    owner = "kanidm";
    mode = "0400";
  };

  sops.secrets."kanidm_idm_admin_pass" = {
    sopsFile = ./secrets.yaml;
    key = "idm_admin_password";
    owner = "kanidm";
    mode = "0400";
  };

  networking.firewall.allowedTCPPorts = [ 8443 ];
}
