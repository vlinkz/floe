{
  writeShellApplication,
  coreutils,
  curl,
  findutils,
  gawk,
  gnugrep,
  gnused,
  s5cmd,
}:

writeShellApplication {
  name = "floe-push-cache";
  runtimeInputs = [
    coreutils
    curl
    findutils
    gawk
    gnugrep
    gnused
    s5cmd
  ];
  text = builtins.readFile ./push-cache.sh;
}
