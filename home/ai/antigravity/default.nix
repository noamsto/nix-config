{pkgs, ...}: {
  # Installs the `agy` binary (Antigravity CLI, from the llm-agents overlay).
  home.packages = [pkgs.antigravity-cli];
}
