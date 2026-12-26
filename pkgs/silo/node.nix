{
  lib,
  buildGo127Module,
  fetchFromGitHub,
  makeWrapper,
  ffmpeg,
  buildNumber ? "",
  builtAt ? "",
}:

let
  pname = "silo-node";
  rev = "189807ced97a126e013d518b29c7524f2a819609";
  version = "0-unstable-2026-12-26";

  # Lightweight transcode/proxy node built with -tags silo_node and CGO_ENABLED=0.
  # It omits libvips and the embedded web UI, matching the Dockerfile's node_darwin stage.
  src = fetchFromGitHub {
    owner = "Silo-Server";
    repo = "silo-server";
    inherit rev;
    sparseCheckout = [
      "cmd"
      "contracts"
      "go.mod"
      "go.sum"
      "internal"
      "migrations"
      "web/embed.go"
      "web/embed_node.go"
    ];
    hash = "sha256-HZSBGbjO/9sDWo2aNATfwkEvZdVSOtb555PG7hwJZcA=";
  };

  buildInfoPkg = "github.com/Silo-Server/silo-server/internal/buildinfo";
in
buildGo127Module {
  inherit pname version src;

  vendorHash = "sha256-ZV/F8LiIKR516/QqmQOaZrH6PnPo7v40Gc9s74Q1q24=";

  env = {
    CGO_ENABLED = "0";
    GOTOOLCHAIN = "local";
  };

  tags = [ "silo_node" ];

  nativeBuildInputs = [ makeWrapper ];

  subPackages = [ "cmd/silo" ];

  # cmd/silo tests import go-sqlite3 which requires CGO, while silo_node is intentionally CGO_ENABLED=0.
  doCheck = false;

  ldflags = [
    "-s"
    "-w"
    "-X ${buildInfoPkg}.revisionOverride=${rev}"
    "-X ${buildInfoPkg}.dirtyOverride=false"
  ]
  ++ lib.optionals (buildNumber != "") [
    "-X ${buildInfoPkg}.buildNumberOverride=${buildNumber}"
  ]
  ++ lib.optionals (builtAt != "") [
    "-X ${buildInfoPkg}.builtAtOverride=${builtAt}"
  ];

  postInstall = ''
    mv "$out/bin/silo" "$out/bin/silo-node"
    wrapProgram "$out/bin/silo-node" \
      --prefix PATH : "${lib.makeBinPath [ ffmpeg ]}"
  '';

  meta = {
    description = "Lightweight transcode and proxy node binary for Silo Server";
    homepage = "https://github.com/Silo-Server/silo-server";
    changelog = "https://github.com/Silo-Server/silo-server/commits/${rev}";
    license = lib.licenses.agpl3Plus;
    mainProgram = "silo-node";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
