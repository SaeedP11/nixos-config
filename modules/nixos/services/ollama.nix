# Local LLM runtime for flixzone's AI gateway
# (~/Projects/spe-vps-config/Projects/flixzone-devzone/service/ai-gateway,
# config/ai-gateway.yaml: url http://127.0.0.1:11434, model qwen3:1.7b).
#
# CUDA on the laptop's MX150 (driver: ../../../hosts/laptop/default.nix).
# nixpkgs' default CUDA architectures start at Turing, so the package is
# built for sm_61 (Pascal) only; that is a local build (unfree CUDA is not
# in the binary cache), once per ollama update. The 2 GB card holds
# qwen3:1.7b with a 4096 context (config/ai-gateway.yaml numCtx); larger
# models spill to the CPU. The gateway runs on the host network, so the
# default listen address 127.0.0.1 is enough and the port stays closed.
{ pkgs, ... }:

{
  services.ollama = {
    enable = true;
    acceleration = "cuda";
    package = pkgs.ollama.override { cudaArches = [ "sm_61" ]; };

    # Pulled by a oneshot unit after ollama starts; ~1.4 GB, once.
    loadModels = [ "qwen3:1.7b" ];

    environmentVariables = {
      # The gateway queues every request itself; one model, one request at
      # a time keeps RAM at ~2 GB next to the dev Docker stack.
      OLLAMA_NUM_PARALLEL = "1";
      OLLAMA_MAX_LOADED_MODELS = "1";
    };
  };
}
