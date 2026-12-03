# Directory and identity for the lab. PocketID (still on CT 104) binds to it at
# ldap://10.0.46.211:3890, and everyone else reaches the admin UI through Caddy.
#
# The three secrets come from the old /etc/lldap/lldap_config.toml: the JWT
# secret keeps existing sessions valid, the admin password is the bootstrap one
# (the database already has the user), and the key seed derives the private key
# that protects stored credentials. Losing the seed with the database means
# reissuing every password.
{
  config,
  lib,
  ...
}:
{
  services.lldap = {
    enable = true;

    settings = {
      # The module defaults to "::"; the old instance bound IPv4 and the lab has
      # no IPv6, so keep it explicit.
      ldap_host = "0.0.0.0";
      http_host = "0.0.0.0";

      http_url = "https://lldap.puccia.org";
      ldap_base_dn = "dc=puccia,dc=org";
      ldap_user_dn = "admin";
      ldap_user_email = "admin@puccia.org";

      # Paths, not values: the files are the sops secrets below.
      jwt_secret_file = config.sops.secrets."lldap_jwt_secret".path;
      ldap_user_pass_file = config.sops.secrets."lldap_admin_pass".path;
    };

    # The key seed has no *_file form, so it travels as an environment variable
    # read by systemd; the file is root-only and never enters the store.
    environmentFile = config.sops.templates."lldap.env".path;

    # The database is authoritative: the admin password in it was set when the
    # instance was created, and the declarative one is only a bootstrap value.
    silenceForceUserPassResetWarning = true;
  };

  # A dynamic user cannot own a file written at activation, and the secrets have
  # to be readable by the service. A static user is the price.
  users.users.lldap = {
    isSystemUser = true;
    group = "lldap";
  };
  users.groups.lldap = { };
  systemd.services.lldap.serviceConfig.DynamicUser = lib.mkForce false;

  sops.secrets."lldap_jwt_secret" = {
    sopsFile = ./secrets.yaml;
    key = "jwt_secret";
    owner = "lldap";
    mode = "0400";
  };

  sops.secrets."lldap_admin_pass" = {
    sopsFile = ./secrets.yaml;
    key = "admin_pass";
    owner = "lldap";
    mode = "0400";
  };

  sops.secrets."lldap_key_seed" = {
    sopsFile = ./secrets.yaml;
    key = "key_seed";
  };

  sops.templates."lldap.env" = {
    content = "LLDAP_KEY_SEED=${config.sops.placeholder."lldap_key_seed"}\n";
    restartUnits = [ "lldap.service" ];
  };

  # 3890 for PocketID and any future LDAP client, 17170 for the admin UI.
  networking.firewall.allowedTCPPorts = [
    3890
    17170
  ];
}
