{
  lib,
  stdenv,
  stdenvNoCC,
  autoPatchelfHook,
  buildGo127Module,
  fetchFromGitHub,
  fetchPnpmDeps,
  pnpmConfigHook,
  nodejs_24,
  pnpm_10,
  pkg-config,
  makeWrapper,
  vips,
  glib,
  libwebp,
  ffmpeg,
  postgresql_18,
  git,
  # Optional runtime dependencies
  withJellyfinWeb ? false,
  prebuiltFrontend ? null,
  buildNumber ? "",
  builtAt ? "",
}:

let
  pname = "silo-server";
  rev = "189807ced97a126e013d518b29c7524f2a819609";
  version = "0-unstable-2026-12-26";

  # Sparse checkout skips web/assets-source (~230 MB of unused design assets)
  # to keep the source fetch and Nix store lean.
  # Replace the placeholder hash after running nix build / nix-prefetch.
  src = fetchFromGitHub {
    owner = "Silo-Server";
    repo = "silo-server";
    inherit rev;
    sparseCheckout = [
      "cmd"
      "contracts"
      "docs/design/schemas"
      "go.mod"
      "go.sum"
      "internal"
      "migrations"
      "web"
    ];
    hash = "sha256-ODD1NFzQSLA0nFxmisko5QoIUGekzVrm04tS+OFvd4Y=";
  };

  frontend =
    if prebuiltFrontend != null then
      prebuiltFrontend
    else
      stdenvNoCC.mkDerivation {
    pname = "${pname}-web";
    inherit version src;

    sourceRoot = "${src.name}/web";

    pnpmDeps = fetchPnpmDeps {
      inherit pname version src;
      pnpm = pnpm_10;
      sourceRoot = "${src.name}/web";
      fetcherVersion = 5;
      hash = "sha256-2xX3LyqnzbQ9AjDIPPz2S+dVDQyO0QYiqDr8lRXeuPc=";
    };

    nativeBuildInputs = [
      nodejs_24
      pnpm_10
      pnpmConfigHook
    ]
    ++ lib.optionals stdenv.hostPlatform.isLinux [
      autoPatchelfHook
    ];

    buildInputs = lib.optionals stdenv.hostPlatform.isLinux [
      stdenv.cc.cc.lib
    ];

    # Only patch prebuilt ELF tools (e.g. tsrs/esbuild) before running build;
    # the output in $out is pure static web assets.
    dontAutoPatchelf = true;

    # contracts/api/v2/fixtures and docs/design/schemas are already unpacked
    # alongside web/ by sparseCheckout.
    preBuild = lib.optionalString stdenv.hostPlatform.isLinux ''
      autoPatchelf node_modules
    '';

    buildPhase = ''
      runHook preBuild
      pnpm run build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      cp -r dist "$out"
      runHook postInstall
    '';
  };

  runtimePath = lib.makeBinPath (
    [
      ffmpeg
      postgresql_18
      git
    ]
    ++ lib.optionals withJellyfinWeb [
      nodejs_24
    ]
  );

  buildInfoPkg = "github.com/Silo-Server/silo-server/internal/buildinfo";
in
buildGo127Module (finalAttrs: {
  inherit pname version src;

  # Replace after running nix build with the computed vendorHash.
  vendorHash = "sha256-ZV/F8LiIKR516/QqmQOaZrH6PnPo7v40Gc9s74Q1q24=";

  # CGO is required for github.com/h2non/bimg (libvips) and go-sqlite3.
  env = {
    CGO_ENABLED = "1";
    # Avoid attempting to download a newer toolchain inside the sandbox.
    GOTOOLCHAIN = "local";
  };

  nativeBuildInputs = [
    pkg-config
    makeWrapper
  ];

  buildInputs = [
    vips
    glib
    libwebp
  ];

  subPackages = [ "cmd/silo" ];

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

  preBuild = ''
    rm -rf web/dist
    cp -r "${frontend}" web/dist
  '';

  postInstall = ''
    wrapProgram "$out/bin/silo" \
      --prefix PATH : "${runtimePath}" \
      ${lib.optionalString withJellyfinWeb ''--set-default NODE_OPTIONS "--use-openssl-ca"''}
  '';

  passthru = {
    inherit frontend src;
  };

  meta = {
    description = "Self-hosted media server for films, series, audiobooks, ebooks, podcasts, and manga";
    homepage = "https://github.com/Silo-Server/silo-server";
    changelog = "https://github.com/Silo-Server/silo-server/commits/${rev}";
    license = lib.licenses.agpl3Plus;
    mainProgram = "silo";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
})
