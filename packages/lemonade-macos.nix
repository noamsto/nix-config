{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
}:
# AMD's Lemonade local-LLM server for macOS, from the official "embeddable"
# release: `lemond` (the server) and `lemonade` (the CLI) with no tray app and
# no installer. nixpkgs' `lemonade` is an unrelated SSH clipboard relay.
# Update: bump `version` and refresh `hash` with `nurl` or
# `nix store prefetch-file --hash-type sha256 <url>`.
stdenvNoCC.mkDerivation rec {
  pname = "lemonade-macos";
  version = "2026.50.7";

  src = fetchurl {
    url = "https://github.com/lemonade-sdk/lemonade/releases/download/v${version}/lemonade-embeddable-${version}-macos-arm64.tar.gz";
    hash = "sha256-HnrOCuisKaEpNX35rPIOmokHquy7HzVq6Z2t4a40ryo=";
  };

  nativeBuildInputs = [makeWrapper];

  installPhase = ''
    runHook preInstall
    # lemond finds resources/ beside its own executable, so keep the release
    # layout intact and expose it through exec wrappers (a symlink in bin/
    # would make the lookup land in bin/).
    mkdir -p $out/libexec/lemonade $out/bin
    cp -r lemond lemonade resources LICENSE $out/libexec/lemonade/
    makeWrapper $out/libexec/lemonade/lemond $out/bin/lemond
    makeWrapper $out/libexec/lemonade/lemonade $out/bin/lemonade
    runHook postInstall
  '';

  # The release binaries are signed Mach-O: leave them untouched.
  dontFixup = true;

  meta = {
    description = "Lemonade local LLM server (macOS release build)";
    homepage = "https://github.com/lemonade-sdk/lemonade";
    license = lib.licenses.asl20;
    platforms = ["aarch64-darwin"];
    mainProgram = "lemonade";
  };
}
