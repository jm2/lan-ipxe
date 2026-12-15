# shellcheck shell=bash
# Installed by setup-debian-workstation.sh in Android Terminal / Googlebook
# guests. Exposes the guest Weston/Sommelier display sockets and software
# Vulkan/OpenGL fallback in both login and non-login shells when the host
# did not pass hardware GPU flags (venus_enabled / gfxstream_enabled).
_android_cmdline=${ANDROID_GUEST_CMDLINE:-/proc/cmdline}
_android_x11_dir=${ANDROID_GUEST_X11_DIR:-/tmp/.X11-unix}
_android_lvp_icd=${ANDROID_GUEST_LVP_ICD:-/usr/share/vulkan/icd.d/lvp_icd.json}

if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    _android_uid=$(id -u 2>/dev/null || true)
    if [ -n "${_android_uid}" ] && [ -d "/run/user/${_android_uid}" ]; then
        export XDG_RUNTIME_DIR="/run/user/${_android_uid}"
    fi
    unset _android_uid
fi

if [ -z "${WAYLAND_DISPLAY:-}" ] && [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    if [ -S "${XDG_RUNTIME_DIR}/wayland-proxy-0" ]; then
        export WAYLAND_DISPLAY="wayland-proxy-0"
    elif [ -S "${XDG_RUNTIME_DIR}/wayland-0" ]; then
        export WAYLAND_DISPLAY="wayland-0"
    elif [ -S "${XDG_RUNTIME_DIR}/wayland-1" ]; then
        export WAYLAND_DISPLAY="wayland-1"
    fi
fi

if [ -z "${DISPLAY:-}" ] && [ -S "${_android_x11_dir}/X0" ]; then
    export DISPLAY=":0"
fi

if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -z "${ELECTRON_OZONE_PLATFORM_HINT+x}" ]; then
    export ELECTRON_OZONE_PLATFORM_HINT="auto"
fi

# Match /usr/local/bin/enable_display in non-login shells without overriding
# hardware GPU passthrough when venus_enabled or gfxstream_enabled is active.
if [ -r "${_android_cmdline}" ] \
    && ! grep -Eq '(^|[[:space:]])(venus_enabled|gfxstream_enabled)([[:space:]]|$)' "${_android_cmdline}" 2>/dev/null; then
    : "${MESA_LOADER_DRIVER_OVERRIDE:=zink}"
    : "${LIBGL_ALWAYS_SOFTWARE:=1}"
    export MESA_LOADER_DRIVER_OVERRIDE LIBGL_ALWAYS_SOFTWARE
    if [ -f "${_android_lvp_icd}" ]; then
        if [ -z "${VK_ICD_FILENAMES+x}" ]; then
            export VK_ICD_FILENAMES="${_android_lvp_icd}"
        fi
        if [ -z "${VK_DRIVER_FILES+x}" ]; then
            export VK_DRIVER_FILES="${_android_lvp_icd}"
        fi
    fi
fi

unset _android_cmdline _android_x11_dir _android_lvp_icd
