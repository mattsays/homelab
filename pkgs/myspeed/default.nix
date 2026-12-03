# MySpeed is not in nixpkgs: it ships as a Docker image built from a Node
# project with two package-locks (the server at the root, the React client under
# client/). This builds both from the tagged source.
#
# The app resolves its static assets with `path.join(__dirname, '../build')` and
# its state with paths relative to the working directory ("data", "bin"), so the
# service runs with WorkingDirectory on a state directory and only the code is
# symlinked in from here.
{
  lib,
  buildNpmPackage,
  fetchFromGitHub,
  fetchNpmDeps,
  nodejs,
}:
let
  version = "1.0.9";
  src = fetchFromGitHub {
    owner = "gnmyt";
    repo = "MySpeed";
    tag = "v${version}";
    hash = "sha256-GcNkp8ju5eovc0qqly5xycqC7g4mQJoT4pNT7x5D3rQ=";
  };

  # The client is its own npm project with its own lockfile.
  clientDeps = fetchNpmDeps {
    src = "${src}/client";
    hash = "sha256-8HSwN+9OatbA6k2doJhe4ELCuslWdFrp7mBkDnvi9/0=";
  };
in
buildNpmPackage {
  pname = "myspeed";
  inherit version src;

  npmDepsHash = "sha256-OOAczNqA0ctFKgrHFD6zqWTrKPEVdEB7vkJ4cmGjDjk=";

  nativeBuildInputs = [ nodejs ];

  dontNpmBuild = true;

  # The two speed-test CLI providers write their downloaded binaries next to
  # their own source, which here is the read-only store. Point them at the
  # working directory instead, where the app already creates ./bin at startup.
  postPatch = ''
    substituteInPlace server/util/providers/loadLibre.js \
      --replace-fail '__dirname + "/../../../bin/"' 'process.cwd() + "/bin/"'
    substituteInPlace server/util/providers/loadOokla.js \
      --replace-fail '__dirname + "/../../../bin/"' 'process.cwd() + "/bin/"'
  '';

  buildPhase = ''
    runHook preBuild

    # vite and its plugins live in the client's own lockfile; the cache above
    # makes this install offline.
    npm ci --offline --prefix client --cache ${clientDeps} --no-audit --no-fund
    # Installed after patchPhase, so their "#!/usr/bin/env node" is still there.
    patchShebangs client/node_modules
    npm run build

    # vite writes into client/build; the server expects it next to server/.
    mv client/build build

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/myspeed
    cp -r build server node_modules package.json $out/lib/myspeed/
    runHook postInstall
  '';

  doCheck = false;

  meta = {
    description = "Self-hosted speed test tracker";
    homepage = "https://github.com/gnmyt/MySpeed";
    license = lib.licenses.mit;
    mainProgram = "myspeed";
  };
}
