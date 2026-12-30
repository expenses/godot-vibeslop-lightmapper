# `nix develop` builds the addon first and provides Godot, uv, and just.
set shell := ["bash", "-euo", "pipefail", "-c"]
godot := "godot --rendering-driver vulkan --audio-driver Dummy"
godot_test := godot + " --resolution 256x256"

default: test

test: seams materials adaptive indirect camera environment inspector sun apply castle

seams:
    {{godot_test}} -s tests/seams.gd

materials:
    {{godot_test}} -s tests/material_validation.gd

indirect:
    mkdir -p build/tests
    {{godot_test}} -s tests/indirect.gd -- "{{justfile_directory()}}/build/tests/indirect.json"
    uv run --python 3.12 tests/indirect.py build/tests/indirect.json

adaptive:
    {{godot_test}} -s tests/adaptive.gd

camera:
    mkdir -p build/tests
    {{godot_test}} -s tests/camera.gd -- "{{justfile_directory()}}/build/tests/camera.bin"
    uv run --python 3.12 tests/camera.py build/tests/camera.bin
    {{godot_test}} -s tests/camera.gd -- "{{justfile_directory()}}/build/tests/camera_lambert.bin" lambert
    uv run --python 3.12 tests/camera.py build/tests/camera_lambert.bin
    @echo 'Default and Lambert camera depths 0 through 5: build/tests/camera*_<depth>_godot.exr and build/tests/camera*_<depth>_mitsuba.exr'

environment:
    mkdir -p build/tests
    {{godot_test}} -s tests/environment_alias.gd
    {{godot_test}} -s tests/camera.gd -- "{{justfile_directory()}}/build/tests/environment.bin" environment
    uv run --python 3.12 tests/camera.py build/tests/environment.bin
    {{godot_test}} -s tests/camera.gd -- "{{justfile_directory()}}/build/tests/environment_sun.bin" environment_sun
    uv run --python 3.12 tests/camera.py build/tests/environment_sun.bin
    {{godot_test}} -s tests/camera.gd -- "{{justfile_directory()}}/build/tests/environment_flat.bin" environment_flat
    uv run --python 3.12 tests/camera.py build/tests/environment_flat.bin
    {{godot_test}} -s tests/camera.gd -- "{{justfile_directory()}}/build/tests/environment_flat_sun.bin" environment_flat_sun
    uv run --python 3.12 tests/camera.py build/tests/environment_flat_sun.bin

inspector:
    godot --headless --editor --audio-driver Dummy -s tests/inspector.gd

sun:
    mkdir -p build/tests/sun
    {{godot_test}} -s tests/sun.gd -- "{{justfile_directory()}}/build/tests/sun"

apply:
    {{godot}} --resolution 320x320 -s tests/apply.gd

# Copy the bundled fixture before importing; never mutate tests/fixtures/castle.
castle:
    rm -rf build/tests/castle-project
    mkdir -p build/tests/castle-project/tests build/tests/castle
    cp -r tests/fixtures/castle/. build/tests/castle-project/
    cp -r addons build/tests/castle-project/
    cp tests/sun.gd build/tests/castle-project/tests/
    godot --path build/tests/castle-project --headless --import --quit
    {{godot}} --path build/tests/castle-project --minimized -s tests/sun.gd -- "{{justfile_directory()}}/build/tests/castle" res://export.glb
