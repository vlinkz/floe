# Strip binaries and scrub leaked build-toolchain references.
{
  pkgs,
  upstream,
  mainProgram,
  strip,
  scrubToolchain,
}:
let
  inherit (pkgs) lib;

  ops = lib.optional scrubToolchain "scrub-toolchain:rust" ++ lib.optional strip "strip-binaries";

  stripBlock = lib.optionalString strip ''
    for f in "$out"/bin/* "$out"/lib/*.so* "$out"/lib/lib*.so*; do
      [ -f "$f" ] || continue
      [ -L "$f" ] && continue
      strip --strip-unneeded "$f" 2>/dev/null || true
    done
  '';

  scrubBlock = lib.optionalString scrubToolchain ''
    toolchains=$(grep -E '^/nix/store/[^-]+-(rust-(minimal|nightly|beta|stable|std)|rustc)-' \
      ${pkgs.writeDirectReferencesToFile upstream} || true)
    for tc in $toolchains; do
      for f in "$out"/bin/*; do
        [ -f "$f" ] || continue
        [ -L "$f" ] && continue
        remove-references-to -t "$tc" "$f"
      done
      hash=$(basename "$tc" | cut -d- -f1)
      if grep -rqF "$hash" "$out" || [ -n "$(find "$out" -lname "*$hash*")" ]; then
        echo "$out still refers to $tc" >&2
        exit 1
      fi
    done
  '';

  smokeBlock = ''
    if [ -x "$out/bin/${mainProgram}" ]; then
      "$out/bin/${mainProgram}" --version > /dev/null 2>&1 || {
        echo "trim smoke test failed for ${mainProgram}" >&2
        exit 1
      }
    fi
  '';
in
pkgs.runCommand "floe-trim"
  {
    nativeBuildInputs = [
      pkgs.removeReferencesTo
      pkgs.binutils
    ];
    meta.mainProgram = mainProgram;
    passthru = { inherit upstream ops; };
  }
  ''
    cp -a --no-preserve=ownership ${upstream} $out
    chmod -R u+w $out
    ${stripBlock}
    ${scrubBlock}
    ${smokeBlock}
  ''
