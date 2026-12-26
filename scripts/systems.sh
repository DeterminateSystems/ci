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
# This asks the flake's schemas only for systems. Evaluation is lazy, so it doesn't evaluate the
# outputs' derivations, which can be slow.
#
# Requires Nix and jq.

set -euo pipefail

inspect="https://flakehub.com/f/DeterminateSystems/inspect/*#contents.excludingOutputPaths.inventory"

flake_url="$(nix flake metadata --json --no-write-lock-file "${1:-.}" | jq -r .url)"

systems="$(
  nix eval \
    --json \
    --no-write-lock-file \
    --override-input flake "$flake_url" \
    "$inspect" \
    --apply '
      inventory:
      let
        systemsOf =
          item:
          if item ? children then
            builtins.concatMap systemsOf (builtins.attrValues item.children)
          else if (item.forSystems or null) == null then
            [ ]
          else
            item.forSystems;
      in
      builtins.concatMap systemsOf (builtins.attrValues inventory)
    ' | jq -c unique
)"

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
