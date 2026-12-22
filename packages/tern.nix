{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  unzip,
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
# Prebuilt x86_64-linux and aarch64-darwin releases from stencil-hq/tern.
# Verify bumps against Stencil's signed manifest before updating the hash:
#   https://build.stencil.so/web/tern/<version>/tern-build-manifest.txt{,.sig}
# (domain prefix "stencil.build-manifest.v1\n", key in upstream install.sh /
# app/tern/src/signed.rs) and GitHub's SHA256SUMS.txt.
let
  version = "1.0.2";
  releaseUrl = "https://github.com/stencil-hq/tern/releases/download/v${version}/Tern-${version}";

  # Suppress crash/freeze uploads across every Tern process (GUI, daemon,
  # remote serve, CLI), including runs before a settings.json exists.
  noCrashReports = "--set-default TERN_CRASH_REPORTS 0";

  meta = {
    description = "GPU-accelerated terminal with persistent sessions and scripting";
    homepage = "https://github.com/stencil-hq/tern";
    license = lib.licenses.mit;
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    mainProgram = "tern";
    platforms = ["x86_64-linux" "aarch64-darwin"];
  };

  darwin = stdenvNoCC.mkDerivation {
    pname = "tern";
    inherit version meta;

    src = fetchurl {
      url = "${releaseUrl}-macos-arm64.zip";
      hash = "sha256-PCMUZ3bxKszicPsjy9VoLbefjQKiwEewQmtz1YG3k9U=";
    };

    sourceRoot = ".";

    nativeBuildInputs = [unzip makeWrapper];

    # The bundle is Developer ID signed and notarized: copy it as is. Any
    # change inside it (stripping, wrapping its binary) breaks the signature,
    # so the CLI wrapper lives outside.
    installPhase = ''
      runHook preInstall
      mkdir -p $out/Applications
      cp -R Tern.app $out/Applications/
      makeWrapper $out/Applications/Tern.app/Contents/MacOS/tern $out/bin/tern ${noCrashReports}
      runHook postInstall
    '';

    dontFixup = true;
  };

  linux = stdenv.mkDerivation {
    pname = "tern";
    inherit version meta;

    src = fetchurl {
      url = "${releaseUrl}-linux-x86_64.tar.gz";
      hash = "sha256-NGXfcuDQF6ykElnilY/edklBXGs4fJDXm1Hfv5K0Bbo=";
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

    postFixup = ''
      wrapProgram $out/bin/tern ${noCrashReports}
    '';
  };
in
  if stdenv.hostPlatform.isDarwin
  then darwin
  else linux
