if not set -q XDG_RUNTIME_DIR
    set -gx XDG_RUNTIME_DIR /tmp/runtime-(id -u)
    mkdir -p -m 0700 $XDG_RUNTIME_DIR
end
