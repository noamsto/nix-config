{
  stdenvNoCC,
  fetchurl,
  unzip,
}: let
  version = "0.5.2";
  system = stdenvNoCC.hostPlatform.system;

  arch =
    {
      aarch64-darwin = "aarch64";
      x86_64-darwin = "x86_64";
    }
    .${
      system
    }
    or (throw "ytm-rs-macos: unsupported system ${system}");

  hashes = {
    aarch64 = "sha256-x+p05UzEaoRDd3NbAUNQWinWrA6nx3j9558RwKSgw78=";
    x86_64 = "sha256-EstZpRq5KhgTq6sRmpwWhTJVjbXe6rPDgamCrmyVWvQ=";
  };
in
  # Renamed Aeri upstream; the bundle, its ID and the command stay ytm-rs.
  stdenvNoCC.mkDerivation {
    pname = "ytm-rs";
    inherit version;

    src = fetchurl {
      url = "https://github.com/grapedjuice/aeri/releases/download/v${version}/aeri-portable-${version}-macos-${arch}.zip";
      hash = hashes.${arch};
    };

    nativeBuildInputs = [unzip];

    installPhase = ''
      runHook preInstall
      mkdir -p $out/Applications
      cp -r ytm-rs.app $out/Applications/
      # portable.txt switches the app to portable mode, which writes data/
      # beside the .app; that is impossible in the read-only store. Removing
      # it invalidates the bundle's ad-hoc code signature (it is listed in
      # CodeResources) and leaves the app's self-updater on: turn Settings >
      # Automatic updates off once on the Mac and bump `version` here instead.
      rm -f $out/Applications/ytm-rs.app/Contents/Resources/portable.txt
      runHook postInstall
    '';

    dontFixup = true;

    meta = {
      description = "Native YouTube Music client (macOS release build)";
      homepage = "https://github.com/grapedjuice/aeri";
      platforms = ["aarch64-darwin" "x86_64-darwin"];
    };
  }
