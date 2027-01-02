{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  copyDesktopItems,
  makeDesktopItem,
  makeWrapper,
  vulkan-loader,
  wayland,
  libxkbcommon,
  libGL,
  libdrm,
  fontconfig,
  libxcb,
  libx11,
  libxshmfence,
}:
# Prebuilt x86_64-linux release from stencil-hq/tern. macOS uses the
# `stencil-tern` Homebrew cask instead.
# Verify bumps against Stencil's signed manifest before updating the hash:
#   https://build.stencil.so/web/tern/<version>/tern-build-manifest.txt{,.sig}
# (domain prefix "stencil.build-manifest.v1\n", key in upstream install.sh /
# app/tern/src/signed.rs) and GitHub's SHA256SUMS.txt.
stdenv.mkDerivation (finalAttrs: {
  pname = "tern";
  version = "1.0.7";

  src = fetchurl {
    url = "https://github.com/stencil-hq/tern/releases/download/v${finalAttrs.version}/Tern-${finalAttrs.version}-linux-x86_64.tar.gz";
    hash = "sha256-t4XbpxiqNQzHwlJhJN1SSoNcj2c1NjuCK/2yW9+jvTI=";
  };

  sourceRoot = "tern";

  nativeBuildInputs = [
    autoPatchelfHook
    copyDesktopItems
    makeWrapper
  ];

  buildInputs = [
    stdenv.cc.cc.lib
  ];

  # Tern dlopens its GUI stack at runtime. Passing these via runtimeDependencies
  # appends them to the ELF RUNPATH instead of wrapping LD_LIBRARY_PATH, so
  # child shells spawned inside Tern never inherit a polluted library path.
  # map lib.getLib is required because autoPatchelfHook appends /lib verbatim
  # and fontconfig's default output is `bin`.
  runtimeDependencies = map lib.getLib [
    vulkan-loader
    wayland
    libxkbcommon
    libGL
    libdrm
    fontconfig
    libxcb
    libx11
    libxshmfence
  ];

  dontStrip = true;

  desktopItems = [
    (makeDesktopItem {
      name = "tern";
      desktopName = "Tern";
      comment = "GPU-accelerated terminal";
      exec = "tern";
      categories = ["System" "TerminalEmulator"];
      terminal = false;
    })
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 tern $out/bin/tern
    install -Dm644 LICENSE $out/share/licenses/tern/LICENSE
    install -Dm644 THIRD-PARTY-NOTICES.txt $out/share/licenses/tern/THIRD-PARTY-NOTICES.txt
    runHook postInstall
  '';

  # Suppress crash/freeze uploads across every Tern process (GUI, daemon,
  # remote serve, CLI), including runs before a settings.json exists.
  postFixup = ''
    wrapProgram $out/bin/tern --set-default TERN_CRASH_REPORTS 0
  '';

  meta = {
    description = "GPU-accelerated terminal with persistent sessions and scripting";
    homepage = "https://github.com/stencil-hq/tern";
    license = lib.licenses.mit;
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    mainProgram = "tern";
    platforms = ["x86_64-linux"];
  };
})
