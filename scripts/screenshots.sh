#!/bin/bash
# Renders the pictures in docs/images with made-up demo data.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product TokenLedger
BIN="$(swift build -c release --show-bin-path)/TokenLedger"
shot() { "$BIN" --render="docs/images/$1.png" --strings="$PWD/Localization" --region=US "${@:2}"; }
shot panel --period=month
shot panel-dark --period=month --dark
shot share --view=card --period=all
shot icon --view=icon --scale=0.5
