# Local LLM runtime for flixzone's AI gateway
# (~/Projects/spe-vps-config/Projects/flixzone-devzone/service/ai-gateway,
# config/ai-gateway.yaml: url http://127.0.0.1:11434, model qwen3:1.7b).
#
# CPU only: the laptop's MX150 has no working driver (see
# ../../../hosts/laptop/default.nix), and `acceleration` is left unset, so
# nothing pulls in CUDA. The gateway runs on the host network, so the
# default listen address 127.0.0.1 is enough and the port stays closed.
{ ... }:

{
  services.ollama = {
    enable = true;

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
