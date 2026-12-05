{
  lib,
  stdenv,
  kitty,
  fetchFromGitHub,
  buildGo126Module,
  makeBinaryWrapper,
  symlinkJoin,
  nerd-fonts,
  fribidi,
  brotli,
  libxrender,
  vulkan-headers,
  vulkan-loader,
  libGL,
  libx11,
  wayland,
}: let
  version = "0.51.0-bidi";

  src = fetchFromGitHub {
    owner = "noamsto";
    repo = "kitty";
    rev = "373c8b9ace71cf73c006ad926dafc854a43c2b38";
    hash = "sha256-3QQGLG5wmgr3leSsHwaWn+JI1hzgTzbQxe7IQeuLnZE=";
  };

  unwrapped = kitty.overrideAttrs (old: {
    pname = "kitty-bidi-unwrapped";
    inherit version src;

    inherit
      ((buildGo126Module {
        pname = "kitty-bidi-go-modules";
        inherit src version;
        vendorHash = "sha256-nK+3w5iJwz7INdWm3q3dWcbRrKpyf7CmC0BRXdI0lFA=";
      }))
      goModules
      ;

    buildInputs =
      old.buildInputs
      ++ [
        fribidi
        brotli
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [
        libxrender
        vulkan-headers
      ];

    # The fork's gpu/ drivers dlopen bare sonames, which do not resolve on NixOS.
    postPatch =
      old.postPatch
      + lib.optionalString stdenv.hostPlatform.isLinux ''
        substituteInPlace gpu/vulkan/driver.c \
          --replace-fail 'libvulkan.so.1' '${lib.getLib vulkan-loader}/lib/libvulkan.so.1'
        substituteInPlace gpu/opengl/egl.c \
          --replace-fail 'libwayland-egl.so.1' '${lib.getLib wayland}/lib/libwayland-egl.so.1' \
          --replace-fail 'libGL.so.1' '${lib.getLib libGL}/lib/libGL.so.1'
        substituteInPlace gpu/opengl/glx.c \
          --replace-fail 'libGL.so.1' '${lib.getLib libGL}/lib/libGL.so.1' \
          --replace-fail 'libX11.so.6' '${lib.getLib libx11}/lib/libX11.so.6' \
          --replace-fail 'libXrender.so.1' '${lib.getLib libxrender}/lib/libXrender.so.1'
        substituteInPlace gpu/vulkan/surfaces.c \
          --replace-fail 'libX11.so.6' '${lib.getLib libx11}/lib/libX11.so.6'
        substituteInPlace glfw/x11_init.c \
          --replace-fail 'libXrender.so.1' '${lib.getLib libxrender}/lib/libXrender.so.1'
      '';

    preCheck =
      old.preCheck
      + ''
        # Give the sandbox a font; fontconfig's default fonts.conf reads $XDG_DATA_HOME/fonts.
        export XDG_DATA_HOME=$TMPDIR/xdg
        mkdir -p $XDG_DATA_HOME/fonts
        ln -s ${nerd-fonts.symbols-only}/share/fonts/truetype $XDG_DATA_HOME/fonts/
      '';
  });
in
  symlinkJoin {
    name = "kitty-bidi-${version}";
    # The fork's own kitty.desktop, kitty-open.desktop, icons and terminfo
    # stand in for stock kitty's, so only one set is installed.
    paths = [unwrapped unwrapped.terminfo];
    nativeBuildInputs = [makeBinaryWrapper];
    passthru = {inherit unwrapped;};
    # KITTY_BIDI is set in the environment rather than via `-o env=...`: a
    # leading option breaks `kitty @`, `kitty +kitten` and `kitty +open`, and the
    # variable still reaches the shells kitty spawns.
    postBuild = ''
      rm $out/bin/kitty
      makeWrapper ${unwrapped}/bin/kitty $out/bin/kitty --set KITTY_BIDI 1
    '';
    meta = {
      inherit (unwrapped.meta) homepage license platforms;
      description = "Kitty with bidirectional text support, replacing stock kitty";
      mainProgram = "kitty";
    };
  }
