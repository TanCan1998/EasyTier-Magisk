#!/system/bin/sh
# Move this process (and whatever it execs next) out of the calling app's
# cgroup. A manager WebUI runs commands inside the manager app cgroup; Android
# freezes that cgroup once the manager is backgrounded. setsid only detaches
# the session, it does not leave the cgroup — writing the PID to the root
# cgroup.procs does.
root=/sys/fs/cgroup/cgroup.procs
if [ -r /proc/self/cgroup ] && [ -w "$root" ]; then
    case "$(sed -n 's/^0::\(.*\)$/\1/p' /proc/self/cgroup | head -n 1)" in
        /) ;;
        *) printf '%s\n' "$$" >"$root" 2>/dev/null || true ;;
    esac
fi
exec "$@"
