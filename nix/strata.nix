# The Strata engine (`strata`), the CPU vision encoder (`strata-vision`) and the
# Python server, laid out as the server expects relative to its working
# directory: build/strata, build-vision/bin/strata-vision, terminal/.
{
  lib,
  cudaPackages,
  cmake,
  ninja,
  autoAddDriverRunpath,
  python3,
  src,
  version,
  # 86 = RTX 3060-3090; the fork's Qwen4 kernels are tuned for sm_86.
  cudaArch ? "86",
}: let
  python = python3.withPackages (ps:
    with ps; [
      numpy
      jinja2
      regex
      pyyaml
      tqdm
      requests
      pillow
      psutil
      zstandard
      truststore
    ]);
in
  cudaPackages.backendStdenv.mkDerivation {
    pname = "strata-qwen4-sm${cudaArch}";
    inherit version src;

    nativeBuildInputs = [
      cmake
      ninja
      cudaPackages.cuda_nvcc
      autoAddDriverRunpath
    ];
    buildInputs = with cudaPackages; [
      cuda_cudart
      cuda_cccl
      libcublas
    ];

    dontUseCmakeConfigure = true;

    buildPhase = ''
      runHook preBuild
      cmake -S engine -B build -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF \
        -DCMAKE_CUDA_ARCHITECTURES=${cudaArch} \
        -DSTRATA_GEOMETRY=q4_lite -DSTRATA_WINDOW_MAX_T=64
      cmake --build build --target strata -j$NIX_BUILD_CORES
      cmake -S terminal/tools/vision -B build-vision -G Ninja -DCMAKE_BUILD_TYPE=Release
      cmake --build build-vision --target strata-vision -j$NIX_BUILD_CORES
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      root=$out/share/strata
      install -Dm755 build/strata $root/build/strata
      install -Dm755 build-vision/bin/strata-vision $root/build-vision/bin/strata-vision
      cp -r terminal $root/terminal
      runHook postInstall
    '';

    passthru = {inherit python;};

    meta = {
      description = "alesha-pro/Strata fork: CUDA engine, CPU vision encoder and server for Qwen4-35B-A3B";
      homepage = "https://github.com/alesha-pro/Strata";
      platforms = ["x86_64-linux"];
    };
  }
