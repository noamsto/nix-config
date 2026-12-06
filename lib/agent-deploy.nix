{lib}: let
  # No query at all: `?dir=`, `?ref=`, `?rev=` or `?narHash=` would let the ref
  # redirect what the root deploy fetches. Remote schemes only, so the build
  # never reads a local path the triggering user could write.
  ch = "[A-Za-z0-9._-]";
  url = "[A-Za-z0-9._~@:+-]";
  githubRef = "github:${ch}+/${ch}+(/${ch}+)?";
  gitRef = "git\\+(https|ssh)://${url}+/(${url}|/)+";
in {
  flakeShapeOk = flake:
    flake
    != null
    && (builtins.match githubRef flake != null || builtins.match gitRef flake != null)
    && !lib.hasInfix ".." flake;

  # Credentials would land in the world-readable unit file and store. On https
  # any userinfo can be a token (`<token>@host`); on ssh only a `:` password can.
  flakeCredentialFree = flake: let
    gitMatch =
      if flake == null
      then null
      else builtins.match "git\\+(https|ssh)://([^/]*)/.*" flake;
    authority = lib.elemAt gitMatch 1;
  in
    gitMatch
    == null
    || (
      if lib.head gitMatch == "https"
      then !lib.hasInfix "@" authority
      else builtins.match "([A-Za-z0-9._~+-]+@)?[A-Za-z0-9._~:+-]+" authority != null
    );

  hostOk = host: builtins.match "[A-Za-z0-9][A-Za-z0-9._-]*" host != null;

  userNameOk = user: builtins.match "[A-Za-z_][A-Za-z0-9._-]*" user != null && user != "ALL";
}
