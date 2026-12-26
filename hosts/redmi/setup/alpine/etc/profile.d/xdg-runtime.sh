if [ -z "$XDG_RUNTIME_DIR" ]; then
	XDG_RUNTIME_DIR=/tmp/runtime-$(id -u)
	mkdir -p -m 0700 "$XDG_RUNTIME_DIR"
	export XDG_RUNTIME_DIR
fi
