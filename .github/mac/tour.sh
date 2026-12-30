#!/bin/bash
# Travail du Mac : tour.sh <dossier des résultats> <étapes…>, parmi types, construire, unites, parcours, ipa.
# Les options (ipad=…, tests=…) sont dans .github/mac/options.
# Rien n'est effacé : chaque tour écrit dans un dossier neuf, et la machine disparaît à la fin.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
OUT="$1"; mkdir -p "$OUT"; shift; STEPS=" $* "; RESULT=0
WORK=$(mktemp -d "${RUNNER_TEMP:?}/travail.XXXXXX")
DD="$RUNNER_TEMP/dd"
want() { [[ "$STEPS" == *" $1 "* ]]; }
option() { sed -n "s/^$1=//p" .github/mac/options 2>/dev/null | tail -1; }
say() { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$OUT/bilan.txt"; }
errors() { grep -E '(error|warning): ' "$1" | sed "s#$PWD/##g" | sort -u > "$2"; grep -c 'error: ' "$2" || true; }
# « etapes » permet de sauter les essais unitaires quand on cherche une panne d'interface.
if want parcours && [ -n "$(option etapes)" ]; then STEPS=" $(option etapes) "; fi
say "commit $(git rev-parse --short HEAD) — $(git log -1 --format=%s)"
say "$(sw_vers -productVersion) $(uname -m) — $(xcodebuild -version | tr '\n' ' ')"

if want types; then
  find Volti -name '*.swift' > "$WORK/fichiers.txt"
  xcrun --sdk iphonesimulator swiftc -typecheck -swift-version 5 -D DEBUG -module-name Volti -enable-testing \
    -target "$(uname -m)-apple-ios17.0-simulator" "@$WORK/fichiers.txt" > "$OUT/types.log" 2>&1
  code=$?
  say "types : code $code, $(errors "$OUT/types.log" "$OUT/types.txt") erreurs"
  if [ $code != 0 ]; then head -100 "$OUT/types.txt"; exit 1; fi
fi

if want construire || want unites || want parcours; then
  if [ ! -s "$RUNNER_TEMP/simulateur" ]; then
    xcrun simctl list devices available -j > "$OUT/simulateurs.json"
    python3 - "$OUT/simulateurs.json" "$(option ipad)" > "$RUNNER_TEMP/simulateur" <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1]))["devices"]
wanted = sys.argv[2] or "iPad Air 11"
found = []
for runtime, devices in data.items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if m:
        for d in devices:
            if d["name"].startswith("iPad"):
                found.append((d["name"].startswith(wanted), int(m[1]), int(m[2]), d["name"], d["udid"]))
print(max(found)[4])
print(max(found)[1:4], file=sys.stderr)
PY
  fi
  SIM=$(cat "$RUNNER_TEMP/simulateur")
  say "simulateur : $(xcrun simctl list devices | grep "$SIM" | head -1 | xargs)"
  (xcrun simctl boot "$SIM"; xcrun simctl bootstatus "$SIM" -b) > "$OUT/demarrage.log" 2>&1 &
  xcodebuild build-for-testing -project Volti.xcodeproj -scheme Volti -configuration Debug -destination "id=$SIM" \
    -derivedDataPath "$DD" -skipMacroValidation CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=singlefile ENABLE_TESTABILITY=YES > "$OUT/construire.log" 2>&1
  code=$?
  say "construction : code $code, $(errors "$OUT/construire.log" "$OUT/construire.txt") erreurs"
  if [ $code != 0 ]; then grep 'error' "$OUT/construire.txt" | head -60; tail -40 "$OUT/construire.log" | cut -c1-600; exit 1; fi
  wait
  xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 2>/dev/null
  say "simulateur prêt"
fi

# Lance une série de tests ; laisse un résumé.
run_tests() { # nom, options…
  local name=$1; shift
  xcodebuild test-without-building -project Volti.xcodeproj -scheme Volti -destination "id=$SIM" -derivedDataPath "$DD" \
    -resultBundlePath "$WORK/$name.xcresult" -parallel-testing-enabled NO \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 240 -maximum-test-execution-time-allowance 420 "$@" > "$OUT/$name.log" 2>&1
  local code=$?
  xcrun xcresulttool get test-results tests --path "$WORK/$name.xcresult" > "$OUT/$name.json" 2>/dev/null
  xcrun xcresulttool get test-results summary --path "$WORK/$name.xcresult" > "$OUT/$name-resume.json" 2>/dev/null
  python3 .github/mac/resume.py "$OUT/$name.json" | tee "$OUT/$name.txt"
  [ $code = 0 ] || RESULT=1
  say "$name : code $code, $(python3 -c "import json;d=json.load(open('$OUT/$name-resume.json'));print(d.get('passedTests'),'réussis,',d.get('failedTests'),'ratés')" 2>/dev/null)"
}

if want unites; then
  if ! curl -sf http://127.0.0.1:8787/v1/status > /dev/null; then
    (cd Serveur && npm ci --silent > "$OUT/npm.log" 2>&1
     WRANGLER_SEND_METRICS=false CI=1 nohup npx wrangler dev --port 8787 --persist-to "$RUNNER_TEMP/serveur" --show-interactive-dev-session=false > "$RUNNER_TEMP/serveur.log" 2>&1 &)
    for _ in $(seq 1 120); do curl -sf http://127.0.0.1:8787/v1/status > /dev/null && break; sleep 0.5; done
    curl -s -X POST http://127.0.0.1:8787/v1/library -d '{"name":"Essai"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["key"])' > "$RUNNER_TEMP/cle" 2>> "$OUT/npm.log"
  fi
  export TEST_RUNNER_VOLTI_SERVER=http://127.0.0.1:8787 TEST_RUNNER_VOLTI_KEY="$(cat "$RUNNER_TEMP/cle")"
  export TEST_RUNNER_VOLTI_NOTES="$OUT/notes"
  run_tests unites -only-testing:VoltiTests
  cat "$OUT/notes/notes.txt" 2>/dev/null | tee -a "$OUT/bilan.txt"
fi

if want parcours; then
  only=(); for t in $(option tests); do only+=("-only-testing:VoltiUITests/$t"); done
  [ ${#only[@]} = 0 ] && only=(-only-testing:VoltiUITests)
  # Si l'app se fige, on note où : la pile du fil principal, une fois par minute.
  (while sleep 40; do
    pid=$(pgrep -f 'Volti.app/Volti$' | head -1); [ -z "$pid" ] && continue
    cpu=$(ps -o %cpu= -p "$pid" | cut -d. -f1 | tr -d ' ')
    [ "${cpu:-0}" -gt 85 ] && { echo "=== $(date -u +%T) cpu $cpu"; sample "$pid" 2 2>/dev/null | sed -n '/Call graph/,/Total number/p' | cut -c1-200 | head -160; }
  done > "$OUT/fige.txt") & WATCH=$!
  run_tests parcours "${only[@]}"
  # Le simulateur ne démarre pas toujours ses services : on le relance une fois si aucun parcours n'est passé.
  if ! grep -q '^✓' "$OUT/parcours.txt"; then
    say "relance du simulateur"
    xcrun simctl shutdown "$SIM"; xcrun simctl boot "$SIM"; xcrun simctl bootstatus "$SIM" -b > /dev/null 2>&1; sleep 45
    xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 --wifiBars 3 2>/dev/null
    mv "$WORK/parcours.xcresult" "$WORK/parcours-rate.xcresult"
    RESULT=0; run_tests parcours "${only[@]}"
  fi
  kill $WATCH 2>/dev/null
  xcrun xcresulttool export attachments --path "$WORK/parcours.xcresult" --output-path "$WORK/pieces" > /dev/null 2>&1
  python3 .github/mac/captures.py "$WORK/pieces" "$OUT/captures"
  mkdir -p "$OUT/plantages"
  find ~/Library/Logs/DiagnosticReports -name 'Volti*' -mmin -40 -exec cp {} "$OUT/plantages" \; 2>/dev/null
  for f in "$OUT"/plantages/*; do [ -f "$f" ] && say "plantage : $(basename "$f")" && head -c 9000 "$f"; done
fi

if want ipa; then
  # L'optimiseur d'Apple plante parfois sur un fichier : on essaie du plus rapide au plus prudent.
  for mode in "singlefile -O" "singlefile -Osize" "singlefile -Onone"; do
    xcodebuild build -project Volti.xcodeproj -scheme Volti -configuration Release -destination 'generic/platform=iOS' \
      -derivedDataPath "$DD-ipa" SWIFT_COMPILATION_MODE="${mode% *}" SWIFT_OPTIMIZATION_LEVEL="${mode#* }" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= > "$OUT/ipa.log" 2>&1
    code=$?
    say "appareil ($mode) : code $code, $(errors "$OUT/ipa.log" "$OUT/ipa.txt") erreurs"
    [ $code = 0 ] && break
    # Une vraie erreur dans le code : inutile d'essayer d'autres réglages.
    [ -s "$OUT/ipa.txt" ] && grep -q 'error: ' "$OUT/ipa.txt" && break
    grep -E '^[0-9]+\.[[:space:]]' "$OUT/ipa.log" | cut -c1-500 | sort -u | head -12
  done
  if [ $code = 0 ]; then
    mkdir -p "$WORK/ipa/Payload"
    ditto "$DD-ipa/Build/Products/Release-iphoneos/Volti.app" "$WORK/ipa/Payload/Volti.app"
    (cd "$WORK/ipa" && zip -qry Volti.ipa Payload) && cp "$WORK/ipa/Volti.ipa" "$OUT/"
    say "IPA : $(du -h "$OUT/Volti.ipa" | cut -f1)"
  else grep 'error' "$OUT/ipa.txt" | head -40; tail -30 "$OUT/ipa.log" | cut -c1-600; RESULT=1; fi
fi
say "fin"
exit $RESULT
