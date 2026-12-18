#!/usr/bin/env bash

#ddev-generated
# Builds the thread-safe (ZTS) PHP that Rapira embeds, for the ddev-rapira add-on.
#
# Rapira 0.11 runs PHP only as ZTS and sury ships only non-thread-safe PHP, so the add-on
# compiles the same PHP version as the image's php-fpm, with the same extensions, into
# /opt/rapira-php. It reads DDEV's ini tree (/etc/php/<v>/embed, symlinked onto fpm's),
# so php.ini values, .ddev/php/*.ini overrides and the xdebug/xhprof toggles apply as they
# do to php-fpm.
#
# Usage: rapira-build-php <php minor version, e.g. 8.5>

set -eux -o pipefail

minor="$1"
prefix=/opt/rapira-php
version="$("php${minor}" -r 'echo PHP_VERSION;')"

# Extensions published on PECL that DDEV's web image enables, in build order: memcached
# and redis compile against igbinary's and msgpack's headers. Versions match sury's
# packages, except igbinary: 3.2.17RC1 is the first PECL release that builds on PHP 8.5
# (sury patches 3.2.16). The flags match what sury's builds report (`php --ri <name>`).
pecl_extensions=(
    "igbinary 3.2.17RC1 91da821443db125282a6aea039f24588dd28ff5d71e8187f6ecc41165bceafbc"
    "msgpack 3.0.0 55306a84797d399c6b269181ec484634f18bea1330bbd9d7405043c597de69cd"
    "apcu 5.1.28 ca9c1820810a168786f8048a4c3f8c9e3fd941407ad1553259fb2e30b5f057bf"
    "yaml 2.3.0 bc8404807a3a4dc896b310af21a7f8063aa238424ff77f27eb6ffa88b5874b8a"
    "uploadprogress 2.0.2 2c63ce727340121044365f0fd83babd60dfa785fa5979fae2520b25dad814226"
    "xmlrpc 1.0.0RC3 65ce03491782f9d9d5e9bc70bfe684255e5afa8486a2960c7a7cab033882a282"
    "imagick 3.8.1 3a3587c0a524c17d0dad9673a160b90cd776e836838474e173b549ed864352ee"
    "memcached 3.4.0 c163434eb0da97c8f45c7ad41d979d381f8b81c49402b1b90b063987fb37972e --enable-memcached-igbinary --enable-memcached-msgpack --enable-memcached-json --enable-memcached-sasl --with-zstd"
    "redis 6.3.0 0d5141f634bd1db6c1ddcda053d25ecf2c4fc1c395430d534fd3f8d51dd7f0b5 --enable-redis-igbinary --enable-redis-msgpack --enable-redis-lzf --enable-redis-zstd --enable-redis-lz4 --with-liblz4"
    "xdebug 3.5.3 f073de91bea046106abf4d6071c963ea71e58571df6ce58948ceca89d121cb2d"
    "xhprof 2.3.10 251aee99c2726ebc6126e1ff0bb2db6e2d5fd22056aa335e84db9f1055d59d95"
)

build_packages=(
    build-essential autoconf bison re2c pkg-config file
    libxml2-dev libssl-dev libsqlite3-dev zlib1g-dev libcurl4-openssl-dev libpq-dev
    libzip-dev libpng-dev libjpeg62-turbo-dev libwebp-dev libfreetype-dev libavif-dev libxpm-dev
    libffi-dev libsodium-dev libargon2-dev libreadline-dev libicu-dev libldap-dev libsasl2-dev
    libxslt1-dev libbz2-dev
    libmagickwand-dev libmemcached-dev libyaml-dev libzstd-dev liblz4-dev
)

installed_before="$(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' | awk '$1 == "ii" { print $2 }')"
apt-get update -qq
apt-get install -y --no-install-recommends "${build_packages[@]}"

source_dir="$(mktemp -d)"
cd "$source_dir"

php_sha256="$(curl -fsSL "https://www.php.net/releases/index.php?json&version=${version}" \
    | jq -r '.source[] | select(.filename | endswith(".tar.gz")) | .sha256')"
curl -fsSL -o php.tar.gz "https://www.php.net/distributions/php-${version}.tar.gz"
echo "${php_sha256}  php.tar.gz" | sha256sum -c -
mkdir php && tar -xzf php.tar.gz -C php --strip-components=1

# Every php-src extension DDEV's image ships as its own module is built shared under the
# same name, so the `extension=` lines in fpm's conf.d load it. The rest is built in, as
# in sury's build. OPcache is always built in since PHP 8.5.
(
    cd php
    ./configure \
        --prefix="$prefix" \
        --with-config-file-path="/etc/php/${minor}/embed" \
        --with-config-file-scan-dir="/etc/php/${minor}/embed/conf.d" \
        --enable-embed=shared --enable-zts --disable-zend-signals \
        --disable-cgi --disable-phpdbg --without-pear \
        --with-openssl --with-zlib --with-sodium --with-password-argon2 --with-pcre-jit \
        --enable-mysqlnd=shared --with-mysqli=shared --enable-pdo=shared \
        --with-pdo-mysql=shared --with-pdo-pgsql=shared --with-pdo-sqlite=shared \
        --with-pgsql=shared --with-sqlite3=shared \
        --enable-xml=shared --enable-dom=shared --enable-simplexml=shared \
        --enable-xmlreader=shared --enable-xmlwriter=shared --with-xsl=shared --enable-soap=shared \
        --enable-bcmath=shared --with-bz2=shared --enable-calendar=shared --enable-ctype=shared \
        --with-curl=shared --enable-exif=shared --with-ffi=shared --enable-fileinfo=shared \
        --enable-ftp=shared \
        --enable-gd=shared --with-jpeg --with-webp --with-freetype --with-avif --with-xpm \
        --with-gettext=shared --with-iconv=shared --enable-intl=shared \
        --with-ldap=shared --with-ldap-sasl \
        --enable-mbstring=shared --disable-mbregex \
        --enable-phar=shared --enable-posix=shared --with-readline=shared \
        --enable-shmop=shared --enable-sockets=shared \
        --enable-sysvmsg=shared --enable-sysvsem=shared --enable-sysvshm=shared \
        --enable-tokenizer=shared --with-zip=shared
    make -j"$(nproc)"
    make install
)

for spec in "${pecl_extensions[@]}"; do
    read -r name pecl_version sha256 configure_flags <<< "$spec"
    curl -fsSL -o "${name}.tgz" "https://pecl.php.net/get/${name}-${pecl_version}.tgz"
    echo "${sha256}  ${name}.tgz" | sha256sum -c -
    mkdir "$name" && tar -xzf "${name}.tgz" -C "$name" --strip-components=1
    extension_source="$name"
    if [ -d "${name}/extension" ]; then
        extension_source="${name}/extension"
    fi
    (
        cd "$extension_source"
        "${prefix}/bin/phpize"
        # shellcheck disable=SC2086
        ./configure --with-php-config="${prefix}/bin/php-config" ${configure_flags:-}
        make -j"$(nproc)"
        make install
    )
done

cd /
rm -rf "$source_dir"
rm -rf /var/lib/apt/lists/*

# Only the build packages this script installed leave again. Libraries the extensions
# link stay because sury's own php packages depend on the same ones; the ldd check below
# proves it.
added_packages=()
for package in "${build_packages[@]}"; do
    if ! grep -qx "$package" <<< "$installed_before"; then
        added_packages+=("$package")
    fi
done
if [ "${#added_packages[@]}" -gt 0 ]; then
    apt-get purge -y --auto-remove "${added_packages[@]}"
fi

extension_dir="$("${prefix}/bin/php-config" --extension-dir)"
if ldd "$prefix/lib/libphp.so" "$extension_dir"/*.so | grep 'not found'; then
    echo "ddev-rapira: a library the thread-safe PHP links was removed with the build packages." >&2
    exit 1
fi

# Every module fpm loads, plus the two DDEV toggles on, has to exist for the thread-safe
# PHP too, or Rapira logs a startup warning for it on every boot.
missing=()
for ini in "/etc/php/${minor}/fpm/conf.d"/*.ini "/etc/php/${minor}/mods-available/xdebug.ini" "/etc/php/${minor}/mods-available/xhprof.ini"; do
    module="$(sed -n 's/^[[:space:]]*\(zend_\)\{0,1\}extension[[:space:]]*=[[:space:]]*\([^[:space:];]*\).*/\2/p' "$ini" | head -n 1)"
    module="${module%.so}"
    if [ -n "$module" ] && [ ! -f "${extension_dir}/${module}.so" ]; then
        missing+=("$module")
    fi
done
if [ "${#missing[@]}" -gt 0 ]; then
    echo "ddev-rapira can't build these modules for thread-safe PHP: ${missing[*]}" >&2
    echo "Remove their php${minor}-* packages from the web image, or ask for them to be added to ddev-rapira." >&2
    exit 1
fi
