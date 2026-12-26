#!/bin/bash
# Business Central on this computer, to try the extension in. The Makefile calls it, and chooses the ports.
#
#   bc.sh build   compile the extension, its tests, and the loader of the lab's stores and items
#   bc.sh up      build, start Business Central, and install what was built
#   bc.sh test    build, install, and run the tests in test/
#   bc.sh down    stop it. What it had in its database is gone, the downloads stay
#
# Microsoft makes Business Central for Windows. The project aldevtools/MsDyn365Bc.On.Linux runs it on Linux.
set -euo pipefail

# Microsoft deletes daily builds after three months and keeps the newest of each version, so an exact one would be gone.
# What has been downloaded is used until .cache/artifacts is deleted.
BC_VERSION=28.5
RUNTIME_COMMIT=38e15844656fa5c9abb7f58bdf51a807c34dc79d
COMPILER_VERSION=17.0.34.45391

here=$(cd "$(dirname "$0")" && pwd)
cache=$here/.cache
runtime=$cache/runtime
artifacts=$cache/artifacts

say() { printf '%s\n' "$*" >&2; }

# One commit, so that nobody else's change arrives unasked.
get_runtime() {
  [ "$(git -C "$runtime" rev-parse HEAD 2> /dev/null)" = "$RUNTIME_COMMIT" ] && return
  say "Getting aldevtools/MsDyn365Bc.On.Linux"
  git init -q "$runtime"
  git -C "$runtime" fetch -q --depth 1 https://github.com/aldevtools/MsDyn365Bc.On.Linux.git "$RUNTIME_COMMIT"
  git -C "$runtime" checkout -q "$RUNTIME_COMMIT"
}

# 2.5 GB to download and 3.3 GB on the disk. The stamp is written when all of it is there.
get_artifacts() {
  [ -f "$artifacts/.bc-artifact-cache" ] && return
  "$runtime/scripts/download-artifacts.sh" sandbox "$BC_VERSION" w1 "$artifacts" >&2
}

get_compiler() {
  local package=microsoft.dynamics.businesscentral.development.tools.linux
  local folder=$cache/compiler-$COMPILER_VERSION
  if [ ! -d "$folder" ]; then
    say "Getting the AL compiler $COMPILER_VERSION"
    curl -fsSL -o "$cache/compiler.zip" \
      "https://api.nuget.org/v3-flatcontainer/$package/$COMPILER_VERSION/$package.$COMPILER_VERSION.nupkg"
    unzip -q "$cache/compiler.zip" -d "$folder.new"
    rm "$cache/compiler.zip"
    mv "$folder.new" "$folder"
  fi
  compiler=$(find "$folder" -name alc -type f | head -1)
  chmod +x "$compiler"
}

# compile NAME [OPTIONS]: the extension in that folder becomes .cache/built/NAME.app. A warning is an error.
compile() {
  local name=$1 cops cop
  shift
  for cop in CodeCop PerTenantExtensionCop UICop; do
    cops=${cops:+$cops,}$(dirname "$compiler")/Microsoft.Dynamics.Nav.$cop.dll
  done
  say "Compiling $name"
  "$compiler" "/project:$here/$name" "/packagecachepath:$cache/symbols" "/out:$cache/built/$name.app" \
    "/analyzer:$cops" /warnaserror+ "$@" >&2
}

build() {
  mkdir -p "$cache"
  get_runtime
  get_artifacts
  get_compiler
  mkdir -p "$cache/symbols" "$cache/built"
  python3 "$runtime/scripts/stage-symbols.py" --app-json "$here/app/app.json" --app-json "$here/test/app.json" \
    --app-json "$here/lab/app.json" --artifact-dir "$artifacts" --out-dir "$cache/symbols" 2> /dev/null || true
  compile app
  cp "$cache/built/app.app" "$cache/symbols/"
  # Tests filter on whatever they like and keep their few texts where they use them.
  compile test /nowarn:AA0210,AA0217
  compile lab
}

is_free() { ! (exec 3<> "/dev/tcp/127.0.0.1/$1") 2> /dev/null; }

# Other projects on the computer may have some of the ports. Docker would only find out at the very end.
check_ports() {
  [ -z "$(docker compose ls --quiet --filter name=navlab-bc)" ] || return 0
  local name next lines='' ours=" $BC_DEV_PORT $BC_ODATA_PORT $BC_API_PORT $BC_CLIENT_PORT $BC_WEBCLIENT_PORT "
  for name in BC_DEV_PORT BC_ODATA_PORT BC_API_PORT BC_CLIENT_PORT BC_WEBCLIENT_PORT; do
    next=${!name}
    is_free "$next" && continue
    while ! is_free "$next" || [[ $ours == *" $next "* ]]; do next=$((next + 1)); done
    say "Another program has port ${!name}."
    ours+="$next "
    lines+="  $name=$next"$'\n'
  done
  [ -z "$lines" ] || { say "Add to .env, and start again:"$'\n'"$lines"; exit 1; }
}

# For the compose file and the scripts of the runtime.
settings() {
  export COMPOSE_PROJECT_NAME=navlab-bc
  export COMPOSE_FILE=$runtime/docker-compose.yml:$here/compose.yaml
  export BC_VERSION BC_COUNTRY=w1 BC_TYPE=sandbox BC_ARTIFACTS_DIR=$artifacts BC_WEBCLIENT=1
  export BC_RUNNER_IMAGE=ghcr.io/aldevtools/msdyn365bc.on.linux/bc-runner:$RUNTIME_COMMIT
  export BC_SERVER_USERNAME=LAB BC_SERVER_PASSWORD=${BC_PASSWORD:?run "make env" first} SA_PASSWORD=$BC_PASSWORD
  # Without the apps that nothing here depends on it starts faster and takes less memory.
  export BC_CLEAR_ALL_APPS=selective
  BC_KEEP_APP_IDS=$(python3 "$runtime/scripts/resolve-keep-app-ids.py" --artifact-dir "$artifacts" \
    --app-json "$here/app/app.json" --app-json "$here/test/app.json" --app-json "$here/lab/app.json" \
    --app-json "$runtime/extensions/TestRunnerExtension/app.json" 2> /dev/null)
  export BC_KEEP_APP_IDS
}

install_built() {
  # shellcheck source=/dev/null
  . "$runtime/scripts/publish-app.sh"
  local name
  for name in app test lab; do
    bc_publish_app "$cache/built/$name.app" "http://localhost:$BC_DEV_PORT/BC/dev"
  done
}

up() {
  check_ports
  build
  settings
  docker compose up --detach --wait
  install_built
  say "Business Central: http://localhost:$BC_WEBCLIENT_PORT (user LAB, password BC_PASSWORD in .env)"
}

run_tests() {
  build
  settings
  install_built
  "$runtime/scripts/run-tests.sh" --app "$cache/built/test.app" --skip-publish \
    --base-url "http://localhost:$BC_ODATA_PORT/BC" --dev-url "http://localhost:$BC_DEV_PORT/BC/dev"
}

case ${1:-} in
  build) build ;;
  up) up ;;
  test) run_tests ;;
  down)
    settings
    docker compose down --volumes
    ;;
  *)
    sed -n '2,8s/^# \{0,1\}//p' "$0"
    exit 2
    ;;
esac
