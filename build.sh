#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p build
touch build/.gdignore
if [ ! -f build/godot-cpp/SConstruct ]; then
    revision=7d69bf214ce5f4bd2a75ce9047f606bdd536e679
    curl -fsSL "https://codeload.github.com/godotengine/godot-cpp/tar.gz/$revision" -o build/cpp.tar.gz
    echo 'a342b531be78c49af85cbec33103c908821fb12bfff940e80bb4ea1cd57579a0  build/cpp.tar.gz' | sha256sum -c -
    mkdir -p build/godot-cpp
    tar -xzf build/cpp.tar.gz --strip-components=1 -C build/godot-cpp
fi
exec scons "$@"
