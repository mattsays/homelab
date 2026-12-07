
# Silo, packaged from the same upstream revision as the image digest the host
# used before: ghcr.io/silo-server/silo-server@sha256:d9d76a5f… is build 3277,
# commit fc871288ed490af9ce42efbd97ff81a3c6be8516 (label
# org.opencontainers.image.revision). The version label below is the upstream
# build number, not a semantic version: Silo is pre-1.0.
#
# The upstream Dockerfile is the build contract this copies:
#   1. web/ is a pnpm/Node frontend (pnpm run build) and is embedded into the
#      Go binary by web/embed.go;
#   2. the Go binary is CGO against libvips through bimg;
#   3. the runtime image adds Jellyfin's FFmpeg, Node/npm (the Jellyfin Web
#      installer is a runtime download/build), git and the PostgreSQL client.
#
# buildGoModule alone cannot produce the server: without step 1 the Go embed
# fails. The frontend is therefore a separate derivation, exactly as upstream
# builds it before copying web/dist into the Go build. The runtime extras are
# in the NixOS service's PATH, not in this package, because they are processes
# the server shells out to rather than libraries it links.
{ lib
, stdenv
, buildGoModule
, fetchFromGitHub
, fetchPnpmDeps
, pnpm_10
, pnpmConfigHook
, nodejs_24
, vips
, pkg-config
, autoPatchelfHook
}:

let
  rev = "fc871288ed490af9ce42efbd97ff81a3c6be8516";
  version = "build-3277";

  src = fetchFromGitHub {
    owner = "Silo-Server";
    repo = "silo-server";
    inherit rev;
    hash = "sha256-7jcxBUkT9kzMgFzWIpJx6ujTxggsRnPvL7NVbBd/nFw=";
  };

  # Upstream builds this with Node 24 and pnpm 10.32.1 in Docker. nixpkgs'
  # pnpm_10 is 10.34.x; the lockfile is the same and the packageManager pin is
  # not enforced by pnpm itself. The build is the upstream pnpm run build,
  # including its typecheck, so a broken frontend fails here and not at the
  # Go embed.
  web = stdenv.mkDerivation {
    pname = "silo-web";
    inherit version src;
    sourceRoot = "source/web";

    nativeBuildInputs = [ nodejs_24 pnpm_10 pnpmConfigHook ];

    pnpmDeps = fetchPnpmDeps {
      pname = "silo-web";
      inherit version;
      src = "${src}/web";
      pnpm = pnpm_10;
      fetcherVersion = 5;
      hash = "sha256-DRzzR7/wRj9jnBplTPo3rozt+HeOMjqu4LfSlNebZSQ=";
    };

    # Upstream runs scripts/typecheck.mjs, which execs a per-platform tsrs
    # binary. That optional package is not reliably materialized by the pnpm
    # fetcher in a Nix build, so use the fallback the script itself chooses on
    # unsupported platforms: tsc -b. The typecheck is the same; only the binary
    # that performs it changes.
    buildPhase = ''
      runHook preBuild
      export NODE_OPTIONS="--max-old-space-size=2048"
      pnpm exec tsc -b
      pnpm exec vite build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -r dist/. $out/
      runHook postInstall
    '';
  };
in
buildGoModule {
  pname = "silo";
  inherit version src;

  nativeBuildInputs = [ pkg-config autoPatchelfHook ];
  buildInputs = [ vips ];

  # go.mod has local replace directives for internal/compat and for two
  # forked modules; go mod vendor resolves them from this source tree.
  vendorHash = "sha256-S8crY8fSEWmSneGUVP9QudG931DSjL3MZLKwkQULDYY=";

  env.CGO_ENABLED = "1";

  # The Go embed is //go:embed all:dist inside web/, so the built frontend
  # has to be in place before the compiler runs.
  preBuild = ''
    rm -rf web/dist
    cp -r ${web} web/dist
    chmod -R u+w web/dist
  '';

  subPackages = [ "cmd/silo" ];

  ldflags = [
    "-X github.com/Silo-Server/silo-server/internal/buildinfo.revisionOverride=fc871288ed490af9ce42efbd97ff81a3c6be8516"
    "-X github.com/Silo-Server/silo-server/internal/buildinfo.dirtyOverride=false"
    "-X github.com/Silo-Server/silo-server/internal/buildinfo.buildNumberOverride=build-3277"
  ];

  passthru = {
    inherit web;
  };

  meta = {
    description = "Self-hosted media streaming server";
    homepage = "https://siloserver.org";
    license = lib.licenses.agpl3Plus;
    mainProgram = "silo";
    platforms = [ "x86_64-linux" "aarch64-linux" ];
  };
}