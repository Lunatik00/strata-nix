# A small OCI image with the layout the server expects in its working
# directory (/opt/strata): build/, build-vision/, terminal/ link into the store,
# models are mounted next to them, and the directory itself stays writable for
# the server's log. The NVIDIA driver comes from the host through CDI
# (`--device nvidia.com/gpu=all`), which mounts /run/opengl-driver, where the
# Nix-built binaries look for libcuda.
{
  dockerTools,
  strata,
  bashInteractive,
  coreutils,
  cacert,
}:
dockerTools.streamLayeredImage {
  name = "strata-nix";
  tag = "latest";
  contents = [strata.python bashInteractive coreutils cacert];
  extraCommands = ''
    mkdir -p opt/strata tmp
    chmod 1777 tmp
    ln -s ${strata}/share/strata/build opt/strata/build
    ln -s ${strata}/share/strata/build-vision opt/strata/build-vision
    ln -s ${strata}/share/strata/terminal opt/strata/terminal
  '';
  config = {
    WorkingDir = "/opt/strata";
    Env = [
      "PATH=/bin"
      "HOME=/tmp"
      "SSL_CERT_FILE=${cacert}/etc/ssl/certs/ca-bundle.crt"
    ];
    Cmd = ["python3" "terminal/serve/server.py" "--help"];
  };
}
