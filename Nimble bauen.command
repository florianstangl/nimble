#!/bin/bash
# Doppelklick genügt: baut Nimble, installiert es und legt die DMG in "Fertig".
cd "$(dirname "$0")"
bash ./build.sh
echo ""
read -n 1 -s -r -p "Taste drücken, um dieses Fenster zu schließen …"
