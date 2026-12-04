{applyKeyed, ...}: {
  imports = [
    (applyKeyed ./agent-skills)
    ../checkout-check.nix
    ./antigravity
    (applyKeyed ./claude-code)
    (applyKeyed ./cursor)
    (applyKeyed ./deja-vu)
    (applyKeyed ./forged)
    ./grok
    (applyKeyed ./hookyard)
    (applyKeyed ./houston)
    ./mcp.nix
    (applyKeyed ./pi)
    ./priors
  ];
}
