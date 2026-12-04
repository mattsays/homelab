# Obsidian's sync database. CouchDB 3.x with the data directory copied as is
# from CT 114; the admin credential is the same hash the old instance had, so
# clients keep working without a password reset.
{
  config,
  ...
}:
{
  services.couchdb = {
    enable = true;

    adminUser = "admin";
    # The password never enters the store: the admins section comes from the
    # sops template below, already hashed.
    adminPass = null;

    bindAddress = "0.0.0.0";
    port = 5984;

    extraConfigFiles = [ config.sops.templates."couchdb-admins.ini".path ];
  };

  sops.secrets."couchdb_admin_hash" = {
    sopsFile = ./secrets.yaml;
    key = "admin_hash";
  };

  sops.templates."couchdb-admins.ini" = {
    content = ''
      [admins]
      admin = ${config.sops.placeholder."couchdb_admin_hash"}
    '';
    owner = "couchdb";
    mode = "0400";
    restartUnits = [ "couchdb.service" ];
  };

  networking.firewall.allowedTCPPorts = [ 5984 ];
}
