#!/bin/bash
# Installs Venule for your user, from this folder:
#   ./install.sh              checks, downloads what is missing (Blood and wgpu-native), compiles and installs
#   ./install.sh --check      only checks
#   ./install.sh --uninstall  removes Venule and any leftovers; keeps Blood and wgpu-native
# It never uses sudo or installs system packages: it says which ones are missing and how to get them.
set -euo pipefail

BLOOD_VERSION=0.0.19
BLOOD_URL=https://github.com/anomalyco/blood/releases/download/v0.0.19/blood-0.0.19-linux-x86_64.tar.gz
BLOOD_SHA256=1ed9c1a22f26a5de04901a0cd2ac4e5dc86fc74dc1151231d30cc01f88a1b9c8
WGPU_VERSION=v29.0.0.0
WGPU_URL=https://github.com/gfx-rs/wgpu-native/releases/download/v29.0.0.0/wgpu-linux-x86_64-release.zip
WGPU_SHA256=cf614af80f23c6364a13f6569e7ae4ca7367ebf6062e3d3d6e80e205264636b4

source_dir=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
blood_dir=$HOME/.blood/toolchains/v$BLOOD_VERSION
wgpu_dir=$HOME/.local/wgpu-native
bin=$HOME/.local/bin/venule
desktop=$HOME/.local/share/applications/venule.desktop
icon=$HOME/.local/share/icons/hicolor/scalable/apps/venule.svg
# La letra que trae Venule y su licencia. Solo la usa Venule: no aparece en las demás aplicaciones.
fonts=$HOME/.local/share/venule/fonts
font_files=(AtkinsonHyperlegibleNext-400.ttf AtkinsonHyperlegibleNext-600.ttf AtkinsonHyperlegibleMono-400.ttf
    OFL-AtkinsonHyperlegibleNext.txt OFL-AtkinsonHyperlegibleMono.txt)
notice=$HOME/.local/share/venule/NOTICE
# Todo lo que se pone.
files=("$bin" "$desktop" "$icon" "$notice" "${font_files[@]/#/"$fonts/"}")
# Lo que ha puesto este instalador, una ruta por línea: solo eso se reemplaza o se quita.
manifest=$HOME/.local/share/venule/instalado
compiler=$wgpu_dir/bin/wgpu-cc
# El SHA-256 del compilador tal como lo dejó este instalador.
compiler_sum=$HOME/.local/share/venule/compilador

# Archivos de versiones anteriores que ya no existen. Si se descomprime una versión encima de otra se quedan
# ahí, y Blood compila todo lo que hay en la carpeta.
old_sources=(view_list.blood view_list_tests.blood)

say() { printf '%s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Carpetas a medio hacer. Están junto a su destino, para que ponerlas en su sitio sea un solo paso.
stages=()
cleanup() { [ "${#stages[@]}" = 0 ] || rm -rf -- "${stages[@]}"; }

# El sistema.

os_release=/etc/os-release
cpuinfo=/proc/cpuinfo
transactional_update=/usr/sbin/transactional-update
font_dirs=(/usr/share/fonts /usr/local/share/fonts "$HOME/.local/share/fonts")

# apt, dnf, pacman, zypper, o nada si no se reconoce.
package_manager() {
    [ -r "$os_release" ] || return 0
    local ids id
    # shellcheck source=/dev/null
    ids=$(ID='' ID_LIKE='' && . "$os_release" && printf '%s %s' "${ID:-}" "${ID_LIKE:-}")
    for id in $ids; do
        case "$id" in
            debian | ubuntu) echo apt; return ;;
            fedora | rhel | centos) echo dnf; return ;;
            arch) echo pacman; return ;;
            opensuse* | suse | sles) echo zypper; return ;;
        esac
    done
}

# Clang 19 o más nuevo; primero el 19, que es con el que se ha probado.
find_clang() {
    local name major
    for name in clang-19 clang clang-2{0..9}; do
        command -v "$name" >/dev/null || continue
        major=$("$name" -dumpversion 2>/dev/null | cut -d. -f1) || continue
        if [[ $major =~ ^[0-9]+$ ]] && [ "$major" -ge 19 ]; then
            command -v "$name"
            return
        fi
    done
    return 1
}

has_vulkan_loader() {
    PATH="$PATH:/sbin:/usr/sbin" ldconfig -p 2>/dev/null | grep 'libvulkan\.so\.1 .*x86-64' >/dev/null
}

has_vulkan_driver() {
    local dir file
    for dir in /usr/share /usr/local/share /etc "$HOME/.local/share"; do
        for file in "$dir"/vulkan/icd.d/*.json; do
            case "$file" in *i686* | *i386*) continue ;; esac
            [ -e "$file" ] && return
        done
    done
    return 1
}

has_header() { [ -e "/usr/include/$1" ] || [ -e "/usr/local/include/$1" ]; }

has_dejavu() {
    if command -v fc-list >/dev/null; then
        fc-list : family | grep -E '(^|,)DejaVu Sans(,|$)' >/dev/null
    else
        # Si falta alguna carpeta, find falla aunque la letra esté en otra: solo cuenta lo que encuentra.
        [ -n "$(find "${font_dirs[@]}" -name DejaVuSans.ttf 2>/dev/null)" ]
    fi
}

# Lo que hace falta y no está, una clave por línea. Las claves son las de `package_for`.
missing_items() {
    find_clang >/dev/null || echo clang
    has_vulkan_loader || echo vulkan
    has_vulkan_driver || echo driver
    # openSUSE las pone en su propia carpeta; wgpu-cc.in también mira ahí.
    has_header wayland-client.h || has_header wayland/wayland-client.h || echo wayland
    has_header xcb/randr.h || echo xcb
    has_header xkbcommon/xkbcommon.h || echo xkbcommon
    has_header freetype2/ft2build.h || echo freetype
    has_header harfbuzz/hb-ft.h || echo harfbuzz
    has_header fontconfig/fontconfig.h || echo fontconfig
    has_dejavu || echo dejavu
    command -v curl >/dev/null || echo curl
    # Blood descarga sus bibliotecas con git.
    command -v git >/dev/null || echo git
    command -v unzip >/dev/null || echo unzip
    command -v setpriv >/dev/null || echo setpriv
}

# « (tienes el N)» si hay un Clang instalado pero es viejo.
old_clang() {
    local major
    major=$(clang -dumpversion 2>/dev/null | cut -d. -f1) || return 0
    [ -z "$major" ] || echo " (you have $major)"
}

describe() {
    case "$1" in
        clang) echo "Clang 19 or newer$(old_clang)" ;;
        vulkan) echo "the Vulkan loader (libvulkan.so.1)" ;;
        driver) echo "a Vulkan driver for your graphics card" ;;
        wayland) echo "the development files of wayland-client" ;;
        xcb) echo "the development files of xcb and xcb-randr" ;;
        dejavu) echo "the DejaVu Sans font" ;;
        curl | git | unzip) echo "$1" ;;
        setpriv) echo "setpriv (from util-linux)" ;;
        *) echo "the development files of $1" ;;
    esac
}

apt_clang() {
    local n
    for n in {19..29}; do
        if apt-cache show "clang-$n" >/dev/null 2>&1; then echo "clang-$n"; return; fi
    done
    echo clang-19
}

# En openSUSE Leap, `clang` a secas es el 17: cada versión tiene su paquete.
zypper_clang() {
    local name
    name=$(zypper --non-interactive --no-refresh search 'clang*' 2>/dev/null |
        awk -F'|' '{ gsub(/ /, "", $2); if ($2 ~ /^clang(19|2[0-9])$/) print $2 }' | sort) || true
    name=${name%%$'\n'*}
    echo "${name:-clang19}"
}

# offered_clang GESTOR: la versión del paquete `clang`, o nada si no se puede saber.
offered_clang() {
    case "$1" in
        dnf) timeout 60 dnf -q repoquery --latest-limit=1 --queryformat '%{version}\n' clang 2>/dev/null ;;
        pacman) LC_ALL=C pacman -Si clang 2>/dev/null | sed -n 's/^Version *: *//p' ;;
    esac | sed -n '1s/[^0-9].*//p' || true
}

# Marcas de las tarjetas gráficas del PC: 0x10de NVIDIA, 0x1002 AMD, 0x8086 Intel.
gpu_vendors() { cat /sys/class/drm/card*/device/vendor 2>/dev/null | sort -u || true; }

# En Arch y openSUSE cada marca va en su paquete. Si no se sabe cuál es, el que dibuja con la CPU.
driver_packages() {
    local vendor found=
    for vendor in $(gpu_vendors); do
        case "$1:$vendor" in
            pacman:0x10de) if [ -d /sys/module/nvidia ]; then echo nvidia-utils; else echo vulkan-nouveau; fi ;;
            pacman:0x1002) echo vulkan-radeon ;;
            pacman:0x8086) echo vulkan-intel ;;
            zypper:0x10de) echo libvulkan_nouveau ;;
            zypper:0x1002) echo libvulkan_radeon ;;
            zypper:0x8086) echo libvulkan_intel ;;
            *) continue ;;
        esac
        found=1
    done
    [ -n "$found" ] || case "$1" in pacman) echo vulkan-swrast ;; zypper) echo libvulkan_lvp ;; esac
}

package_for() {
    case "$1:$2" in
        apt:clang) apt_clang ;;
        zypper:clang) zypper_clang ;;
        *:clang) echo clang ;;
        apt:vulkan | zypper:vulkan) echo libvulkan1 ;;
        dnf:vulkan) echo vulkan-loader ;;
        pacman:vulkan) echo vulkan-icd-loader ;;
        apt:driver | dnf:driver) echo mesa-vulkan-drivers ;;
        *:driver) driver_packages "$1" ;;
        apt:wayland) echo libwayland-dev ;;
        apt:xcb) echo libxcb1-dev libxcb-randr0-dev ;;
        apt:xkbcommon | apt:freetype | apt:harfbuzz | apt:fontconfig) echo "lib$2-dev" ;;
        apt:dejavu) echo fonts-dejavu-core ;;
        dnf:dejavu) echo dejavu-sans-fonts ;;
        pacman:dejavu) echo ttf-dejavu ;;
        zypper:dejavu) echo dejavu-fonts ;;
        pacman:xcb) echo libxcb ;;
        pacman:xkbcommon) echo libxkbcommon ;;
        pacman:freetype) echo freetype2 ;;
        *:xcb | *:xkbcommon) echo "lib$2-devel" ;;
        zypper:freetype) echo freetype2-devel ;;
        *:setpriv) echo util-linux ;;
        *:curl | *:git | *:unzip | pacman:*) echo "$2" ;;
        *) echo "$2-devel" ;;
    esac
}

# install_command GESTOR CLAVE...: la orden que instala lo que falta.
install_command() {
    local manager=$1 item packages=()
    shift
    for item in "$@"; do
        # Sin comillas: puede ser más de un paquete.
        # shellcheck disable=SC2207
        packages+=($(package_for "$manager" "$item"))
    done
    case "$manager" in
        pacman) echo "sudo pacman -S --needed ${packages[*]}" ;;
        # Fedora Silverblue, Bazzite y similares.
        dnf) if [ -e /run/ostree-booted ]; then echo "sudo rpm-ostree install ${packages[*]}  (and reboot)"; else echo "sudo dnf install ${packages[*]}"; fi ;;
        # openSUSE MicroOS, Aeon y similares, que no dejan instalar en el sistema en marcha.
        zypper) if [ -x "$transactional_update" ]; then echo "sudo transactional-update pkg install ${packages[*]}  (and reboot)"; else echo "sudo zypper install ${packages[*]}"; fi ;;
        *) echo "sudo $manager install ${packages[*]}" ;;
    esac
}

# Las comprobaciones.

check_machine() {
    [ "$(uname -s)" = Linux ] || die "Venule only works on Linux."
    [ "$(uname -m)" = x86_64 ] || die "Venule only works on 64-bit PCs (x86_64) and this one is $(uname -m)."
    grep -qw avx2 "$cpuinfo" ||
        die "This processor has no AVX2 and Blood needs it: an Intel Haswell (2013), an AMD Zen (2017) or newer."
    case "$HOME" in
        *[\"\`\$\\%\']* | *$'\n'*) die "The path of your home folder has symbols this installer cannot handle: $HOME" ;;
    esac
}

check_packages() {
    local missing item manager major
    mapfile -t missing < <(missing_items)
    if [ "${#missing[@]}" = 0 ]; then
        say "System packages: all there."
        return
    fi
    say "Missing:"
    for item in "${missing[@]}"; do say "  - $(describe "$item")"; done
    manager=$(package_manager)
    say ""
    if [ -z "$manager" ]; then
        say "Unknown distribution: install them with its package manager and run ./install.sh again"
        return 1
    fi
    say "Install them with this command and run ./install.sh again"
    say "  $(install_command "$manager" "${missing[@]}")"
    if [ "$manager" = apt ] && [[ " ${missing[*]} " == *" clang "* ]]; then
        say "If apt cannot find that Clang, it is at https://apt.llvm.org"
    fi
    if [[ $manager =~ ^(dnf|pacman)$ && " ${missing[*]} " == *" clang "* ]]; then
        major=$(offered_clang "$manager")
        if [[ $major =~ ^[0-9]+$ ]] && [ "$major" -lt 19 ]; then
            warn "the clang package of your distribution is version $major and 19 or newer is needed: that command is not enough. Upgrade the distribution or install a newer Clang yourself."
        fi
    fi
    if [[ " ${missing[*]} " == *" driver "* ]]; then
        say "With an NVIDIA card its official driver also works, and already includes Vulkan."
    fi
    return 1
}

check_kubectl() {
    local found
    if ! found=$(command -v kubectl); then
        warn "kubectl not found. Venule needs it for your cluster: https://kubernetes.io/docs/tasks/tools/"
        return
    fi
    case "$found $(readlink -f "$found")" in
        */snap/* | */snap)
            warn "your kubectl is a snap. If Venule dies suddenly, the connection to the cluster could stay open. Better use the kubectl from https://kubernetes.io/docs/tasks/tools/"
            ;;
    esac
}

blood_ready() { [ "$("$blood_dir/blood" --version 2>/dev/null | cut -d' ' -f2)" = "$BLOOD_VERSION" ]; }
wgpu_ready() {
    [ -e "$wgpu_dir/lib/libwgpu_native.so" ] && [ -e "$wgpu_dir/include/webgpu/wgpu.h" ] &&
        grep -qxF "$WGPU_VERSION" "$wgpu_dir/wgpu-native-meta/wgpu-native-git-tag" 2>/dev/null
}

exists() { [ -e "$1" ] || [ -L "$1" ]; }

# Nada de lo que ya hubiera se sobrescribe.
check_existing() {
    local file
    if blood_ready; then
        say "Blood $BLOOD_VERSION: already there."
    elif exists "$blood_dir"; then
        die "$blood_dir exists, but it is not a working Blood $BLOOD_VERSION. Leaving it alone: move it elsewhere and run ./install.sh again"
    else
        say "Blood $BLOOD_VERSION: will be downloaded (120 MB) to ~/.blood"
    fi
    if wgpu_ready; then
        say "wgpu-native $WGPU_VERSION: already there."
    elif exists "$wgpu_dir"; then
        die "$wgpu_dir exists, but it is not wgpu-native $WGPU_VERSION. Leaving it alone: move it elsewhere and run ./install.sh again"
    else
        say "wgpu-native $WGPU_VERSION: will be downloaded (16 MB) to ~/.local/wgpu-native"
    fi
    if exists "$compiler" && ! grep -q '^# Clang para Blood + ui en Linux' "$compiler"; then
        die "$compiler exists and is not from Venule. Leaving it alone: move it elsewhere and run ./install.sh again"
    fi
    for file in "${files[@]}"; do
        if exists "$file" && ! installed "$file"; then
            die "$file exists and this installer did not put it there. Leaving it alone: move it elsewhere and run ./install.sh again"
        fi
    done
}

installed() { grep -qxF -- "$1" "$manifest" 2>/dev/null; }

# La instalación.

# download URL SHA256 ARCHIVO
download() {
    say "Downloading ${1##*/}..."
    curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' -o "$3" "$1" || die "could not download $1"
    printf '%s  %s\n' "$2" "$3" | sha256sum --check --status ||
        die "the file downloaded from $1 is not the expected one (its SHA-256 does not match). It has not been installed."
}

# new_stage CARPETA: crea en ella una carpeta de trabajo y deja su ruta en `stage`.
new_stage() {
    mkdir -p "$1"
    stage=$(mktemp -d "$1/.venule.XXXXXX")
    stages+=("$stage")
}

install_blood() {
    blood_ready && return
    new_stage "$(dirname "$blood_dir")"
    download "$BLOOD_URL" "$BLOOD_SHA256" "$stage/blood.tar.gz"
    mkdir "$stage/new"
    tar -xzf "$stage/blood.tar.gz" -C "$stage/new" --no-same-owner
    "$stage/new/blood" --version >/dev/null || die "Blood does not start on this system."
    mv -T "$stage/new" "$blood_dir"
    # Solo si no hay otro Blood: el que tengas sigue siendo el que se usa por defecto.
    if ! exists "$HOME/.blood/default" && ! exists "$HOME/.blood/bin/blood"; then
        mkdir -p "$HOME/.blood/bin"
        ln -s "toolchains/v$BLOOD_VERSION" "$HOME/.blood/default"
        ln -s ../default/blood "$HOME/.blood/bin/blood"
    fi
}

install_wgpu() {
    wgpu_ready && return
    new_stage "$(dirname "$wgpu_dir")"
    download "$WGPU_URL" "$WGPU_SHA256" "$stage/wgpu.zip"
    unzip -q "$stage/wgpu.zip" -d "$stage/new"
    mkdir -p "$stage/new/bin"
    mv -T "$stage/new" "$wgpu_dir"
}

# El compilador que usa Blood (tools/wgpu-cc.in). Se rehace si es nuestro, por si ha cambiado Clang.
install_compiler() {
    local text sum
    text=$(<"$source_dir/tools/wgpu-cc.in")
    new_stage "$wgpu_dir/bin"
    printf '%s\n' "${text//@CLANG@/"$(find_clang)"}" >"$stage/wgpu-cc"
    chmod 755 "$stage/wgpu-cc"
    sum=$(sha256sum <"$stage/wgpu-cc")
    mkdir -p "$(dirname "$compiler_sum")"
    echo "$sum" >"$compiler_sum"
    mv -T "$stage/wgpu-cc" "$compiler"
}

# put MODO ORIGEN DESTINO: lo pone de un solo paso, aunque Venule esté abierto.
put() {
    new_stage "$(dirname "$3")"
    install -m "$1" "$2" "$stage/new"
    mv -T "$stage/new" "$3"
}

# Que el escritorio vea el icono y la ficha sin cerrar la sesión. Si algo falta o falla, no pasa nada.
refresh_menu() {
    local theme=$HOME/.local/share/icons/hicolor tool
    touch -c "$theme" 2>/dev/null || true
    if [ -e "$theme/icon-theme.cache" ] && command -v gtk-update-icon-cache >/dev/null; then
        timeout 20 gtk-update-icon-cache -qtf "$theme" >/dev/null 2>&1 || true
    fi
    if command -v update-desktop-database >/dev/null; then
        timeout 20 update-desktop-database -q "$(dirname "$desktop")" >/dev/null 2>&1 || true
    fi
    for tool in kbuildsycoca6 kbuildsycoca5; do
        command -v "$tool" >/dev/null || continue
        timeout 20 "$tool" >/dev/null 2>&1 || true
        break
    done
}

install_venule() {
    local built text name code=$source_dir left=()
    new_stage "$HOME/.local/share/venule"
    built=$stage
    for name in "${old_sources[@]}"; do
        if exists "$source_dir/$name"; then left+=("$name"); fi
    done
    if [ "${#left[@]}" != 0 ]; then
        # No se borran: se compila una copia sin ellos.
        warn "these files are from an older version and are not used; you can delete them: ${left[*]}"
        code=$built/code
        mkdir "$code"
        cp -R -- "$source_dir"/*.blood "$source_dir/package.lock" "$source_dir/assets" "$code"
        [ ! -d "$source_dir/.blood" ] || cp -R -- "$source_dir/.blood" "$code"
        (cd "$code" && rm -f -- "${left[@]}")
    fi
    say "Compiling Venule (the first time it downloads its libraries and takes about a minute)..."
    (
        # Aquí dentro `set -e` no actúa: de ahí los &&.
        export BLOOD_CC="$wgpu_dir/bin/wgpu-cc"
        cd "$code" && "$blood_dir/blood" pkg fetch && "$blood_dir/blood" build --release venule.main -o "$built/venule"
    ) >"$built/log" 2>&1 || {
        cat "$built/log" >&2
        die "Venule does not compile."
    }
    text=$(<"$source_dir/desktop/venule.desktop.in")
    printf '%s\n' "${text//@BIN@/"$bin"}" >"$built/venule.desktop"
    printf '%s\n' "${files[@]}" >"$built/instalado"
    put 644 "$built/instalado" "$manifest"
    for name in "${font_files[@]}"; do put 644 "$source_dir/assets/fonts/$name" "$fonts/$name"; done
    put 644 "$source_dir/NOTICE" "$notice"
    put 755 "$built/venule" "$bin"
    # El icono, antes que la ficha: el escritorio lo busca en cuanto la ve y recuerda que no estaba.
    put 644 "$source_dir/desktop/venule.svg" "$icon"
    put 644 "$built/venule.desktop" "$desktop"
    refresh_menu
}

# Las carpetas de trabajo de `new_stage` que dejó una instalación cortada de golpe.
remove_stages() {
    local dir left
    for dir in "$(dirname "$blood_dir")" "$(dirname "$wgpu_dir")" "$(dirname "$compiler")" "$(dirname "$manifest")" \
        "$fonts" "$(dirname "$bin")" "$(dirname "$desktop")" "$(dirname "$icon")"; do
        for left in "$dir"/.venule.??????; do
            # Los enlaces no los crea este instalador.
            if [ ! -d "$left" ] || [ -L "$left" ]; then continue; fi
            rm -rf -- "$left"
            removed=1
        done
    done
}

uninstall() {
    local file removed='' kept=''
    remove_stages
    for file in "${files[@]}"; do
        installed "$file" || continue
        rm -f -- "$file"
        removed=1
    done
    if [ -e "$compiler_sum" ]; then
        if [ -f "$compiler" ] && [ "$(sha256sum <"$compiler")" = "$(<"$compiler_sum")" ]; then
            rm -f -- "$compiler"
            rmdir "$(dirname "$compiler")" 2>/dev/null || true
        elif exists "$compiler"; then
            kept=1
        fi
        removed=1
    fi
    [ -n "$removed" ] || [ -e "$manifest" ] || die "Venule is not installed with this installer."
    rm -f -- "$manifest" "$compiler_sum"
    rmdir "$fonts" "$(dirname "$manifest")" 2>/dev/null || true
    say "Venule is uninstalled. Blood (~/.blood) and wgpu-native (~/.local/wgpu-native) are still there."
    [ -z "$kept" ] || say "$compiler is still there too: not removed because it has changed since it was installed."
}

main() {
    local mode=${1:-install}
    case "$mode" in
        install | --check | --uninstall) ;;
        *) sed -n '2,6s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; [ "$mode" = --help ] || [ "$mode" = -h ]; return ;;
    esac
    [ "$(id -u)" != 0 ] || die "run it as your user, without sudo."
    trap cleanup EXIT
    if [ "$mode" = --uninstall ]; then uninstall; return; fi

    check_machine
    check_kubectl
    check_packages || exit 1
    check_existing
    [ "$mode" = install ] || return 0

    install_blood
    install_wgpu
    install_compiler
    install_venule
    say "Venule is installed. Open it from the applications menu or with: venule"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) say "Your terminal does not look for programs in ~/.local/bin; meanwhile: $bin" ;;
    esac
}

# Con `source`, los tests usan las funciones sin instalar nada.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
