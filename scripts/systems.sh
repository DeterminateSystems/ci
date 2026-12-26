#!/usr/bin/env bash
#
# List the Nix systems that a flake has outputs for, as JSON.
#
#   ./scripts/systems.sh [flake]
#
# If RUNNER_MAP is set to a JSON object of Nix systems to GitHub Actions runners, print a job matrix
# instead, with only the systems that have a runner:
#
#   RUNNER_MAP='{ "x86_64-linux": "ubuntu-latest" }' ./scripts/systems.sh
#
# This doesn't evaluate the outputs' derivations, which can be slow.
#
# Requires Nix and jq.

set -euo pipefail

flake="${1:-.}"

# `nix flake show` doesn't evaluate outputs for systems other than the current one, and only marks
# them as filtered. No output is for the system none-none, so this evaluates none of them.
#
# This gives the path of each filtered output, such as ["packages","x86_64-linux"]. legacyPackages is
# left out since `nix flake check` doesn't build it.
outputs="$(
  nix flake show --json --no-write-lock-file --system none-none "$flake" | jq -c '
    def filtered($path):
      if .filtered? then $path
      else (.children? // {}) | to_entries[] | .key as $key | .value | filtered($path + [$key])
      end;
    [
      .inventory | to_entries[] | select(.key != "legacyPackages")
      | .key as $key | .value.output | filtered([$key])
    ]
  '
)"

# Most outputs have their system in their path.
is_system='^(aarch64|armv[5-7][a-z]*|i686|powerpc64(le)?|riscv(32|64)|x86_64)-[a-z]+$'
systems="$(jq -c --arg re "$is_system" '[.[] | map(select(test($re)))[0] // empty]' <<< "$outputs")"

# Others don't, such as nixosConfigurations.my-machine, so get their systems from their values.
unresolved="$(
  jq -c --arg re "$is_system" \
    'map(select(any(.[]; test($re)) | not)) | group_by(.[0])[] | { output: .[0][0], paths: map(.[1:]) }' \
    <<< "$outputs"
)"
while IFS= read -r group; do
  [ -n "$group" ] || continue
  output="$(jq -r .output <<< "$group")"
  # As a Nix string.
  paths="$(jq -r '.paths | tojson | tojson | gsub("\\$\\{"; "\\${")' <<< "$group")"
  more="$(
    nix eval --json --no-write-lock-file "$flake#.$output" --apply "
      output:
      let
        systemOf =
          value:
          # Home Manager
          if value ? activationPackage then
            value.activationPackage.system
          # nix-darwin
          else if value ? system.system then
            value.system.system
          # Derivations
          else if value ? system then
            value.system
          # NixOS
          else
            value.pkgs.stdenv.hostPlatform.system;
      in
      map (path: systemOf (builtins.foldl' (value: name: value.\${name}) output path)) (
        builtins.fromJSON $paths
      )
    "
  )"
  systems="$(jq -c --argjson more "$more" '. + $more' <<< "$systems")"
done <<< "$unresolved"

systems="$(jq -c unique <<< "$systems")"

if [ -z "${RUNNER_MAP:-}" ]; then
  echo "$systems"
  exit
fi

# Warnings go to stderr, which GitHub Actions also reads for annotations.
jq -r --argjson runners "$RUNNER_MAP" \
  '.[] | select($runners[.] == null) | "::warning::The flake has outputs for \(.), but runner-map has no runner for that system"' \
  <<< "$systems" >&2

matrix="$(
  jq -c --argjson runners "$RUNNER_MAP" \
    'map(select($runners[.] != null) | { "nix-system": ., runner: $runners[.] })' \
    <<< "$systems"
)"

if [ "$matrix" = "[]" ]; then
  echo "::warning::The flake has no outputs for any system in runner-map" >&2
fi

echo "$matrix"
