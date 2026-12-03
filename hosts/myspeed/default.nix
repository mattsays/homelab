# Speed test history. MySpeed is not packaged in nixpkgs, so pkgs/ builds it
# from the tagged source (server + React client).
#
# The app resolves its assets with `path.join(__dirname, '../build')` and its
# state with paths relative to the working directory ("data", "bin"): the code
# is symlinked read-only from the store, the state lives in /var/lib/myspeed.
{
  pkgs,
  ...
}:
let
  myspeed = pkgs.callPackage ../../pkgs/myspeed { };
in
{
  users.users.myspeed = {
    isSystemUser = true;
    group = "myspeed";
  };
  users.groups.myspeed = { };

  systemd.tmpfiles.rules = [
    "L+ /var/lib/myspeed/server - - - - ${myspeed}/lib/myspeed/server"
    "L+ /var/lib/myspeed/build - - - - ${myspeed}/lib/myspeed/build"
    "L+ /var/lib/myspeed/node_modules - - - - ${myspeed}/lib/myspeed/node_modules"
    "L+ /var/lib/myspeed/package.json - - - - ${myspeed}/lib/myspeed/package.json"
  ];

  systemd.services.myspeed = {
    description = "MySpeed, self-hosted speed test tracker";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];

    serviceConfig = {
      User = "myspeed";
      Group = "myspeed";
      WorkingDirectory = "/var/lib/myspeed";
      StateDirectory = "myspeed";
      ExecStart = "${pkgs.nodejs}/bin/node server";
      Environment = [
        "NODE_ENV=production"
        "SERVER_PORT=5216"
      ];
      Restart = "always";
    };
  };

  networking.firewall.allowedTCPPorts = [ 5216 ];
}
