{lib}: let
  # Generated from pi-bolt-compiled 1.4.0 (embedded Pi 1.7.0, the interactive
  # and, with piBoltForWorkers on, the worker consumer)
  # via: PI_OFFLINE=1 pi --list-models  (providers openrouter, anthropic;
  # context >= 1M; families deepseek/kimi/qwen/glm + anthropic opus/sonnet). With piBoltForWorkers off, stock pi 1.8.0 workers do not
  # support thresholdPercent and read a different settings dir; re-check this
  # table on a pi-bolt bump.
  largeContextModels = [
    {
      provider = "anthropic";
      model = "claude-opus-4-6";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-opus-4-7";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-opus-4-8";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-opus-5";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-opus-5-5";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-sonnet-4-6";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-sonnet-5";
      window = 1000000;
    }
    {
      provider = "anthropic";
      model = "claude-sonnet-5-5";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4-flash-0731";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4-flash-0731:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4-flash-vision-exp";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4-pro";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4-pro-0813";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4.1-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4.1-flash-1017";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4.1-flash-1017:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "deepseek/deepseek-v4.1-flash:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "moonshotai/kimi-k3";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "moonshotai/kimi-k3.1-pro";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "moonshotai/kimi-k3.1-pro:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "moonshotai/kimi-k3:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen-plus";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3-coder-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.5-flash-02-23";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.5-plus-02-15";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.5-plus-20260420";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.6-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.6-plus";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.7-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.7-max";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.7-plus";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.8-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.8-max-0902";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.8-max-prime";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen3.8-omni-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "qwen/qwen4-max";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.2";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.2:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3-flash";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3-flash:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3-flashx";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3-flashx-legal";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3-prime";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "z-ai/glm-5.3:batch";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "~deepseek/deepseek-flash-latest";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "~deepseek/deepseek-pro-latest";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "~deepseek/deepseek-v4-flash-latest";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "~moonshotai/kimi-latest";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "~z-ai/glm-flash-latest";
      window = 1000000;
    }
    {
      provider = "openrouter";
      model = "~z-ai/glm-latest";
      window = 1000000;
    }
  ];

  thresholdPercent = window: lib.max 1 (lib.min 100 (builtins.div (400000 * 100) window));

  modelOverrides = builtins.listToAttrs (map (r: lib.nameValuePair "${r.provider}/${r.model}" {thresholdPercent = thresholdPercent r.window;}) largeContextModels);

  mergeJq = ''
    ($m | del(.compaction)) as $top
    | . + $top
    | .compaction = ((.compaction // {}) * ($m.compaction // {}))
  '';
in {
  inherit
    largeContextModels
    thresholdPercent
    modelOverrides
    mergeJq
    ;
}
