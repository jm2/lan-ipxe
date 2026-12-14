# shellcheck shell=bash
# Installed by setup-debian-workstation.sh in Android Terminal / Googlebook
# guests. Redirects high-churn build and package caches onto the VM's local
# ext4 disk ($HOME/.cache) so workspaces under the virtiofs mount
# (/mnt/shared, /storage/emulated/10) avoid Android FUSE metadata overhead.
_android_guest_cache=${XDG_CACHE_HOME:-$HOME/.cache}
: "${PYTHONPYCACHEPREFIX:=${_android_guest_cache}/pycache}"
: "${CCACHE_DIR:=${_android_guest_cache}/ccache}"
: "${PIP_CACHE_DIR:=${_android_guest_cache}/pip}"
: "${NPM_CONFIG_CACHE:=${_android_guest_cache}/npm}"
: "${UV_CACHE_DIR:=${_android_guest_cache}/uv}"
export PYTHONPYCACHEPREFIX CCACHE_DIR PIP_CACHE_DIR NPM_CONFIG_CACHE UV_CACHE_DIR
unset _android_guest_cache
