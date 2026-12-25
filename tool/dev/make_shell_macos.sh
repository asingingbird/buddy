#!/bin/sh
# The shell `make` runs each recipe line in on macOS (see the Makefile).
#
# macOS gives a shell 256 open files by default. `pub` downloads and unpacks
# dependencies in parallel, and sherpa_onnx alone brings a dozen large
# per-platform archives, so `dart run` / `flutter pub get` fail with "Too many
# open files (errno 24)". Raise the soft limit for this recipe, then run it with
# the system shell. A failed raise is ignored: the recipe still runs.
ulimit -n 10240 2>/dev/null || ulimit -n "$(sysctl -n kern.maxfilesperproc 2>/dev/null)" 2>/dev/null || true
exec /bin/sh "$@"
