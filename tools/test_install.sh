#!/bin/bash
# Prueba install.sh de principio a fin, con una carpeta personal temporal y sin permisos de root.
# Descarga Blood y wgpu-native de verdad (unos 140 MB). Necesita Xvfb y xdotool, y que estén los
# paquetes que pide install.sh.
set -u
cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
tmp=$(mktemp -d) || exit 1
chmod 755 "$tmp"
app_pid='' xvfb_pid=''
cleanup() {
    [ -n "$app_pid" ] && kill "$app_pid" 2>/dev/null
    [ -n "$xvfb_pid" ] && kill "$xvfb_pid" 2>/dev/null
    rm -rf "$tmp"
}
trap cleanup EXIT

fail() {
    echo "FALLO: $*" >&2
    [ -s "$tmp/out" ] && sed 's/^/  | /' "$tmp/out" >&2
    exit 1
}

# Con espacios, que es donde se rompen las comillas.
home="$tmp/mi casa"
src="$tmp/mis cosas/venule"
mkdir -p "$home" "$src"
tar -c --exclude=./.git --exclude=./.blood . | tar -x -C "$src"
as_user=()
if [ "$(id -u)" = 0 ]; then
    chown -R 65534:65534 "$tmp"
    as_user=(setpriv --reuid=65534 --regid=65534 --clear-groups)
    HOME="$home" "$src/install.sh" --check >"$tmp/out" 2>&1 && fail "se deja ejecutar como root"
fi

run() { env -u BLOOD_CC HOME="$home" "${as_user[@]}" "$@" >"$tmp/out" 2>&1; }
# inside CÓDIGO: lo ejecuta con las funciones del instalador.
inside() { run bash -c 'source "$1/install.sh"; trap cleanup EXIT; eval "$2"' - "$src" "$1"; }
expect() { grep -qF -- "$1" "$tmp/out" || fail "falta «$1»"; }

# Distribuciones. En `stubs`, lo que haría su gestor de paquetes.
stubs='offered_clang() { echo 21; }'
distro() { # NOMBRE CONTENIDO GESTOR ORDEN [TRANSACTIONAL_UPDATE]
    printf '%b' "$2" >"$tmp/os-release"
    inside "os_release='$tmp/os-release'; echo \"gestor=\$(package_manager)\"
        missing_items() { echo clang; echo wayland; }; apt_clang() { echo clang-19; }
        transactional_update='$tmp/${5:-no-hay}'; $stubs
        check_packages" && fail "$1: con paquetes sin instalar tenía que fallar"
    grep -qxF "gestor=$3" "$tmp/out" || fail "$1: no es «$3»"
    expect "$4"
}
distro Ubuntu 'NAME="Ubuntu"\nID=ubuntu\nID_LIKE=debian\n' apt "sudo apt install clang-19 libwayland-dev"
distro Debian 'ID=debian\n' apt "sudo apt install clang-19 libwayland-dev"
distro Mint 'ID=linuxmint\nID_LIKE="ubuntu debian"\n' apt "https://apt.llvm.org"
distro Fedora 'ID=fedora\n' dnf "install clang wayland-devel"
distro Rocky 'ID="rocky"\nID_LIKE="rhel centos fedora"\n' dnf "install clang wayland-devel"
distro Arch 'ID=arch\n' pacman "sudo pacman -S --needed clang wayland"
distro Manjaro 'ID=manjaro\nID_LIKE=arch\n' pacman "sudo pacman -S --needed clang wayland"
grep -q WARNING "$tmp/out" && fail "avisa de un Clang que vale"
# shellcheck disable=SC2016
clang17='dnf() { echo 17.0.6; }; pacman() { echo "Repository      : extra"; echo "Version         : 17.0.6-1"; }
    timeout() { shift; "$@"; }'
stubs=$clang17
for name in fedora:dnf arch:pacman; do
    distro "$name con un Clang viejo" "ID=${name%:*}\n" "${name#*:}" "clang wayland"
    expect "the clang package of your distribution is version 17"
done
# shellcheck disable=SC2016
stubs='zypper() { [ "$*" = "--non-interactive --no-refresh search clang*" ] || return 1
    printf "%s\n" "S | Name | Summary | Type" "--+--" "i | clang | x | package" "  | clang17 | x | package" "  | clang19-devel | x | package" "  | clang20 | x | package" "  | clang21 | x | package"; }'
distro Leap 'ID="opensuse-leap"\nID_LIKE="suse opensuse"\n' zypper "sudo zypper install clang20 wayland-devel"
: >"$tmp/transactional-update"
chmod 755 "$tmp/transactional-update"
distro MicroOS 'ID="opensuse-microos"\nID_LIKE="suse opensuse opensuse-tumbleweed"\n' zypper \
    "sudo transactional-update pkg install clang20 wayland-devel  (and reboot)" transactional-update
stubs='zypper() { return 104; }'
distro Tumbleweed 'ID="opensuse-tumbleweed"\nID_LIKE="opensuse suse"\n' zypper "sudo zypper install clang19 wayland-devel"
stubs=
distro NixOS 'ID=nixos\n' "" "Unknown distribution"
expect "Clang 19 or newer"
grep -q sudo "$tmp/out" && fail "da una orden para una distribución que no conoce"

# El PC.
printf 'flags : fpu sse4_2 avx\n' >"$tmp/cpuinfo"
inside "cpuinfo='$tmp/cpuinfo'; check_machine" && fail "acepta un procesador sin AVX2"
expect "AVX2"
inside "uname() { [ \$1 = -s ] && echo Linux || echo aarch64; }; check_machine" && fail "acepta un ARM"
expect "aarch64"

# La letra, sin fc-list y con carpetas que no existen.
mkdir -p "$tmp/fonts/ttf" "$tmp/no fonts"
: >"$tmp/fonts/ttf/DejaVuSans.ttf"
chown -R --reference="$home" "$tmp/fonts" "$tmp/no fonts"
# shellcheck disable=SC2016
no_fc_list='command() { [ "$2" != fc-list ] && builtin command "$@"; }'
inside "$no_fc_list; font_dirs=('$tmp/falta' '$tmp/fonts' '$tmp/falta2'); has_dejavu" || fail "no ve la letra sin fc-list"
inside "$no_fc_list; font_dirs=('$tmp/falta' '$tmp/no fonts'); has_dejavu" && fail "ve una letra que no está"

# kubectl.
mkdir -p "$tmp/snap/bin" "$tmp/plain"
printf '#!/bin/sh\n' | tee "$tmp/snap/bin/kubectl" >"$tmp/plain/kubectl"
chmod 755 "$tmp/snap/bin/kubectl" "$tmp/plain/kubectl"
inside "PATH='$tmp/snap/bin':\$PATH; check_kubectl" || fail "un kubectl de snap no puede parar"
expect "is a snap"
inside "PATH='$tmp/plain':\$PATH; check_kubectl"
[ -s "$tmp/out" ] && fail "avisa de un kubectl normal"
inside "command() { return 1; }; check_kubectl" || fail "sin kubectl no puede parar"
expect "kubectl not found"

# Una descarga que no es la esperada no deja nada.
# shellcheck disable=SC2016
inside 'curl() { while [ "$1" != -o ]; do shift; done; echo malo >"$2"; }; install_blood' && fail "acepta una descarga cambiada"
expect "SHA-256"
[ -z "$(find "$home/.blood" ! -type d)$(ls -A "$home/.blood/toolchains")" ] || fail "quedan restos de una descarga cambiada"
rm -rf "$home/.blood"

# Solo comprobar.
run "$src/install.sh" --check || fail "--check falla: ¿faltan paquetes en este PC?"
[ -z "$(ls -A "$home")" ] || fail "--check ha creado algo"

# Lo que ya hubiera no se toca.
mkdir -p "$home/.local/wgpu-native" "$home/.local/bin"
echo mio | tee "$home/.local/wgpu-native/algo" >"$home/.local/bin/venule"
chown -R --reference="$home" "$home/.local"
run "$src/install.sh" && fail "sigue adelante con otro wgpu-native"
expect "wgpu-native exists, but it is not"
[ "$(cat "$home/.local/wgpu-native/algo")" = mio ] || fail "ha tocado otro wgpu-native"
rm -r "$home/.local/wgpu-native"
run "$src/install.sh" && fail "sigue adelante con otro venule"
expect "this installer did not put it there"
[ "$(cat "$home/.local/bin/venule")" = mio ] || fail "ha tocado otro venule"
[ -e "$home/.blood" ] && fail "ha descargado antes de comprobar"
rm "$home/.local/bin/venule"
# Un wgpu-native bueno con un compilador ajeno: se dice al comprobar, no después de descargar.
mkdir -p "$home/.local/wgpu-native/bin"
echo '#!/bin/sh' >"$home/.local/wgpu-native/bin/wgpu-cc"
chown -R --reference="$home" "$home/.local"
inside "wgpu_ready() { true; }; check_existing" && fail "da por bueno un compilador ajeno"
expect "wgpu-cc exists and is not from Venule"
rm -r "$home/.local/wgpu-native"

# Instalar.
echo "Instalando; tarda un poco..."
run "$src/install.sh" || fail "no se instala"
bin="$home/.local/bin/venule"
for file in "$bin" "$home/.local/share/applications/venule.desktop" \
    "$home/.local/share/icons/hicolor/scalable/apps/venule.svg" "$home/.local/share/venule/NOTICE" \
    "$home/.local/share/venule/fonts/OFL-AtkinsonHyperlegibleNext.txt"; do
    [ -s "$file" ] || fail "no está $file"
done
grep -qxF "Exec=\"$bin\"" "$home/.local/share/applications/venule.desktop" || fail "el .desktop no abre $bin"
if command -v desktop-file-validate >/dev/null; then
    desktop-file-validate "$home/.local/share/applications/venule.desktop" || fail "el .desktop no es válido"
fi
for name in Next-400 Next-600 Mono-400; do
    cmp -s "$src/assets/fonts/AtkinsonHyperlegible$name.ttf" "$home/.local/share/venule/fonts/AtkinsonHyperlegible$name.ttf" ||
        fail "no está la letra $name"
done
[ -z "$(find "$home" -name '.venule.*')" ] || fail "quedan carpetas de trabajo"
# Otra vez, con la carpeta descomprimida encima de una versión anterior: no descarga nada y reemplaza lo suyo.
echo 'fn main() { esto no compila }' | tee "$src/view_list.blood" >"$src/view_list_tests.blood"
run "$src/install.sh" || fail "no se puede instalar encima"
grep -q Downloading "$tmp/out" && fail "vuelve a descargar"
expect "you can delete them: view_list.blood view_list_tests.blood"
[ -e "$src/view_list.blood" ] || fail "ha borrado un archivo de la carpeta del código"
# Todo código que se haya quitado alguna vez está en la lista del instalador.
if [ -d .git ]; then
    for name in $(git log --no-renames --diff-filter=D --name-only --format= -- ':(glob)*.blood' | sort -u); do
        [ -e "$name" ] || grep -q "^old_sources=.*\b$name\b" install.sh || fail "$name ya no existe y falta en old_sources"
    done
fi

# El programa instalado, sin variables de entorno ni la carpeta del código: abre su ventana.
exec 3<>"$tmp/display"
Xvfb -displayfd 3 -screen 0 1280x800x24 >/dev/null 2>&1 &
xvfb_pid=$!
for _ in $(seq 100); do [ -s "$tmp/display" ] && break; sleep 0.1; done
DISPLAY=":$(head -1 "$tmp/display")"
export DISPLAY
# Desde otra carpeta, para que no encuentre la letra del código.
env -i -C / HOME="$home" DISPLAY="$DISPLAY" PATH="$src/tools/fake:/usr/bin:/bin" "${as_user[@]}" "$bin" >"$tmp/out" 2>&1 &
app_pid=$!
for _ in $(seq 60); do
    win=$(xdotool search --onlyvisible --name '^Venule$' 2>/dev/null | head -1)
    [ -n "$win" ] && break
    sleep 0.1
done
[ -n "$win" ] || fail "el programa instalado no abre su ventana"
sleep 1
for name in Next-400 Mono-400; do
    grep -qF "/.local/share/venule/fonts/AtkinsonHyperlegible$name.ttf" "/proc/$app_pid/maps" || fail "no usa la letra $name instalada"
done
xdotool windowfocus "$win" key ctrl+q
wait "$app_pid" || fail "el programa instalado acaba mal"
app_pid=''

# Desinstalar: también se van las carpetas a medio hacer y el compilador, si nadie lo ha cambiado.
compiler="$home/.local/wgpu-native/bin/wgpu-cc"
mkdir "$home/.blood/toolchains/.venule.Ab12Cd" "$home/.local/.venule.Ab12Cd" "$home/.local/bin/.venule.mia" "$home/.local/bin/.venule.Ab12Cd"
echo x >"$home/.local/.venule.Ab12Cd/wgpu.zip"
ln -s "$home/.blood" "$home/.local/share/applications/.venule.Ab12Cd"
chown -R -h --reference="$home" "$home/.local" "$home/.blood"
run "$src/install.sh" --uninstall || fail "no se desinstala"
expect "Blood (~/.blood) and wgpu-native (~/.local/wgpu-native) are still there"
grep -q "wgpu-cc" "$tmp/out" && fail "habla de un compilador que ha quitado"
[ -e "$compiler" ] && fail "queda el compilador"
[ -d "$home/.local/bin/.venule.mia" ] || fail "ha quitado una carpeta que no era suya"
[ -L "$home/.local/share/applications/.venule.Ab12Cd" ] || fail "ha quitado un enlace que no era suyo"
rm -r "$home/.local/bin/.venule.mia" "$home/.local/share/applications/.venule.Ab12Cd"
# El historial de Latido es del usuario: se queda.
[ -d "$home/.local/state/venule" ] || fail "ha quitado el historial"
left=$(find "$home" -path "$home/.local/state" -prune -o \( -iname '*venule*' -o -name instalado -o -name compilador \) -print)
[ -z "$left" ] || fail "quedan restos: $left"
for file in "$home/.blood/default/blood" "$home/.local/wgpu-native/lib/libwgpu_native.so"; do
    [ -e "$file" ] || fail "ha quitado $file"
done
run "$src/install.sh" --uninstall && fail "desinstalar dos veces tenía que avisar"
expect "is not installed"

# Restos de una instalación que no llegó a acabar, y un compilador cambiado a mano: ese se queda.
inside 'install_compiler' || fail "no se puede volver a poner el compilador"
echo '# mío' >>"$compiler"
mkdir "$home/.local/.venule.Ab12Cd"
run "$src/install.sh" --uninstall || fail "no quita los restos sin Venule instalado"
[ -e "$home/.local/.venule.Ab12Cd" ] && fail "quedan restos de una instalación a medias"
[ -e "$compiler" ] || fail "ha quitado un compilador cambiado a mano"
expect "wgpu-cc"
expect "not removed because it has changed"

echo OK
