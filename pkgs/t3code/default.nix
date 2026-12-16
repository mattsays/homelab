# T3 Code's self-contained Linux CLI is a GitHub release archive, not an npm
# package or a source build. It bundles the server, the web client, the native
# node-pty module and the resource monitor; only the launcher and the provider
# CLIs come from the outside.
#
# The revision matches the desktop release on the Mac (0.1.15): linked
# environments and thread moves expect both machines to speak the same
# protocol. The pinned nixpkgs carries 0.1.8, so the host uses this derivation
# instead of pkgs.t3code.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  antigravity-cli,
  bash,
  cacert,
  cloudflared,
  coreutils,
  curl,
  findutils,
  gh,
  git,
  gnugrep,
  gnused,
  jq,
  nodejs_26,
  opencode,
  openssh,
  ripgrep,
}:
let
  version = "0.1.15";

  # T3 launches these from PATH when it starts an agent or a git/gh action.
  runtimePackages = [
    antigravity-cli
    bash
    cacert
    coreutils
    curl
    findutils
    gh
    git
    gnugrep
    gnused
    jq
    nodejs_26
    opencode
    openssh
    ripgrep
  ];
in
stdenv.mkDerivation {
  pname = "t3code-server";
  inherit version;

  src = fetchurl {
    url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/t3-${version}-linux-x64.tar.gz";
    # SHA256SUMS of the v0.1.15 release, converted to SRI.
    hash = "sha256-6oCRPN+2yCNhTKwRDchrMtx6n7M2nO2s6gKe8IQU56Q=";
  };

  sourceRoot = "t3-${version}-linux-x64";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];

  # libstdc++/libgcc_s are not part of the archive; glibc and libutil are
  # found through the standard NixOS stub. libatomic.so.1 ships in the
  # archive's own lib/ next to t3, reached with its $ORIGIN/lib rpath.
  buildInputs = [ stdenv.cc.cc.lib ];
  # libatomic is bundled; the musl prebuilds and the optional Vulkan backend
  # belong to other environments and are not loaded on NixOS.
  autoPatchelfIgnoreMissingDeps = [
    "libatomic.so.1"
    "libc.musl-x86_64.so.1"
    "libvulkan.so.1"
  ];

  dontConfigure = true;
  dontBuild = true;
  # The Node single-executable binary stores its embedded snapshot in sections
  # that Nix's automatic strip breaks; the loader segfaults before main.
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/libexec/t3code"
    cp -r . "$out/libexec/t3code"
    chmod -R u+w "$out/libexec/t3code"
    chmod +x \
      "$out/libexec/t3code/t3" \
      "$out/libexec/t3code/resource-monitor/linux-x64/t3-resource-monitor"

    makeWrapper "$out/libexec/t3code/t3" "$out/bin/t3" \
      --prefix PATH : ${lib.makeBinPath runtimePackages} \
      --set-default T3CODE_CLOUDFLARED_PATH ${lib.getExe cloudflared} \
      --set-default T3CODE_RESOURCE_MONITOR_PATH "$out/libexec/t3code/resource-monitor/linux-x64/t3-resource-monitor"

    runHook postInstall
  '';

  # autoPatchelf replaces rpaths; keep the bundled libatomic reachable.
  postFixup = ''
    patchelf --add-rpath '$ORIGIN/lib' "$out/libexec/t3code/t3"
  '';

  meta = {
    description = "Always-on control plane for coding agents";
    homepage = "https://t3.codes";
    license = lib.licenses.mit;
    mainProgram = "t3";
    platforms = [ "x86_64-linux" ];
  };
}
