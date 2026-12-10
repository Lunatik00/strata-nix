# strata-nix

A Nix flake that builds the [alesha-pro/Strata](https://github.com/alesha-pro/Strata) fork of
[Strata](https://github.com/Niko1221/Strata) for **Qwen4-35B-A3B on one RTX 3090** (`sm_86`), and a
small OCI image to serve it with Docker or Podman.

The fork carries `sm_86` kernels and DFlash 2 drafting that upstream does not have yet. On one 3090
it decodes at roughly **210-310 tok/s** single stream, with the CPU vision encoder (0 MiB of VRAM).

## What it builds

| Output | What it is |
|---|---|
| `packages.x86_64-linux.strata` | `build/strata` (CUDA engine, `STRATA_GEOMETRY=q4_lite`, `STRATA_WINDOW_MAX_T=64`), `build-vision/bin/strata-vision` (CPU vision encoder) and `terminal/` (the Python server), under `share/strata/` |
| `packages.x86_64-linux.image` | a script that streams an OCI image `strata-nix:latest` with that layout in `/opt/strata` and a Python env with the server's packages |

The fork is pinned as the flake input `strata-src`. To move to a newer commit:

```sh
nix flake update strata-src
```

CUDA is `cudaPackages_12_8` from nixpkgs (unfree). The flake suggests the
`cache.nixos-cuda.org` binary cache for the toolkit; the engine itself is always compiled locally.

## Build

```sh
nix build .#strata                       # engine + vision + server
nix build .#image && ./result | docker load   # image strata-nix:latest
```

## Prepare a model

The engine reads a native pack plus the GGUF trunk. With the turnkey GSQ-RCO pack from
[alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF](https://huggingface.co/alesha-pro/Qwen4-35B-A3B-GSQ-RCO-Uncensored-GGUF)
downloaded to `./models/qwen4-gsq` (see that repo's README for the file list):

```sh
docker run --rm -v ./models/qwen4-gsq:/opt/strata/qwen4-gsq -v ./models/packs:/opt/strata/packs strata-nix:latest \
  bash -c 'python3 terminal/tools/qwen4_split_gguf.py \
             --gguf qwen4-gsq/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
             --out  qwen4-gsq/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-trunk40.gguf &&
           python3 terminal/tools/iq_pack.py \
             --gguf qwen4-gsq/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-trunk40.gguf \
             --out  packs/qwen4-gsq-iq3xxs --compat-bf16'
```

The same two steps work for Unsloth's `UD-IQ4_XS` (19 GB, fills a 24 GB card).

## Run as a NixOS service

`nixosModules.default` adds `services.strata`: one systemd unit `strata-<name>.service` per instance,
all on the same port and conflicting with each other, so starting one stops the other. Each
instance's `settings` is the server's JSON config; the module fills in `exe`, `cwd` and `log`, links
the package layout into `/var/lib/strata` so stock relative paths (`terminal/data/...`) still work,
reads the API key through `LoadCredential`, and caps memory with `MemoryMax`.

```nix
{
  inputs.strata-nix.url = "github:Lunatik00/strata-nix";
  # ...
  modules = [
    strata-nix.nixosModules.default
    {
      services.strata = {
        enable = true;
        apiKeyFile = "/run/secrets/strata-api-key";
        autoStart = "small";                 # or null
        memoryMax = "19G";
        instances.small.settings = {
          args = [ "--pack" "/models/packs/qwen4-gsq-iq3xxs" "--native" "/models/qwen4-gsq/...-trunk40.gguf"
                   "--ple-gguf" "/ssd/ngram/Qwen4-35B-A3B-ngram-IQ4_NL.gguf" "--ple-io" "direct" /* ... */ ];
          vision = { mmproj = "/models/qwen4-gsq/mmproj-F16.gguf"; model = "/models/qwen4-gsq/...-trunk40.gguf"; gpu = false; };
          tokenizer = "/models/packs/qwen4-gsq-iq3xxs/tokenizer";
          model_name = "qwen4-35b-a3b";
        };
        instances.big.settings = { /* another build */ };
      };
    }
  ];
}
```

The default user is a `strata` system user; set `services.strata.user` to an account that can read
the model files if they live elsewhere. Start and stop with `systemctl start strata-small` /
`systemctl stop strata-small`.

## Run with Docker

```yaml
services:
  strata:
    image: strata-nix:latest
    restart: unless-stopped
    devices: [nvidia.com/gpu=all]        # CDI; mounts the host driver at /run/opengl-driver
    ports: ["127.0.0.1:8080:18451"]
    ulimits: {memlock: -1}
    shm_size: 2g
    mem_limit: 19g                       # see the notes below
    memswap_limit: 19g
    volumes:
      - ./configs:/opt/strata/qwen-configs:ro
      - ./models/qwen4-gsq:/opt/strata/qwen4-gsq:ro
      - ./models/packs:/opt/strata/packs:ro
      - /path/on/an/ssd/ngram:/ngram:ro
    environment:
      CUDA_DEVICE_ORDER: PCI_BUS_ID
      STRATA_NO_ARENA_THP: "1"
      STRATA_GDN_SPLIT: "16"
      STRATA_MOE_SH9: "0"
      STRATA_API_KEY: ${API_KEY}
    command: >-
      python3 terminal/serve/server.py --engine strata
      --config qwen-configs/small.json --host 0.0.0.0 --port 18451
```

Start from the model repo's `configs/strata-qwen4-gsq-iq3xxs-1x3090-uncensored.json`, with the changes
below. The API is OpenAI- and Anthropic-compatible at `/v1`.

## Notes from running it

- **Keep the n-gram table off a spinning disk.** The 11.5 GB n-gram (PLE) table is read every token.
  From an HDD with `--ple-io mmap` decode fell to ~13 tok/s; from an NVMe with `--ple-io direct` it is
  210-310 tok/s. `--ple-io ram` is just as fast but locks 11.5 GB of RAM.
- **Cap the container's memory.** On a 32 GB machine the stock config (`--ple-io ram`, experts staged
  in RAM) took the whole host down during load. With `mem_limit` the worst case is the container
  being killed; add `--memory-limit-mib` with the same value so the engine plans for it.
- **VRAM:** with a desktop on the same card (~2.4 GB), IQ3_XXS at 128K context uses ~20 GB in total
  and UD-IQ4_XS ~23.8 GB. Both keep all 10,240 experts on the GPU.
- **Vision** runs on the CPU (`"vision": {"gpu": false}` and `--vision`), about 1.6-1.8 s per image.
- The fork's packs are *uncensored* and load a control vector by default
  (`--control-vector-scaled`). Remove those three flags for the stock model.

## License

The Nix expressions in this repository are MIT. Strata and the fork are under their own licenses.
