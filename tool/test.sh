#!/usr/bin/env bash
# Runs the unit tests without compiling OpenCV for the host (the tests never call it).
# dartcv4's skip_build is global, so it is switched on only for this run.
set -u
cd "$(dirname "$0")/.."
cp pubspec.yaml pubspec.yaml.bak
trap 'mv -f pubspec.yaml.bak pubspec.yaml' EXIT
sed -i 's/^    dartcv4:$/    dartcv4:\n      skip_build: true/' pubspec.yaml
flutter test "$@"
