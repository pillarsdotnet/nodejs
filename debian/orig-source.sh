#!/bin/bash
# Fetch both upstreams this package is built from and write them as an orig
# tarball plus one component, so dpkg-buildpackage builds offline:
#
#   nodejs_<v>.orig.tar.xz             node, repacked per debian/copyright
#   nodejs_<v>.orig-types-node.tar.xz  @types/node, the second upstream
#
# WHY THERE ARE TWO. The nodejs binary package ships @types/node, which is
# DefinitelyTyped and is NOT in node's git tree or its release tarball:
# debian/rules reads types-node/package.json for ${types:Node},
# debian/nodejs.install.in installs types-node/*.d.ts, and debian/control
# declares Provides: node-types-node with that version. A single-tarball
# source therefore fails at dh_install, forty minutes into a build, on a
# missing path. The +~cs component of the version IS that package's version.
#
# WHAT THIS REPLACED, and why. Until 2026-12-27 the source came from Ubuntu's
# .dsc, named in .forgejo/upstream.conf. Ubuntu drops a superseded source from
# the pool the moment it is replaced, with no notice and no pool index to read
# - so the pin 404'd repeatedly, three times in December alone, and each repin
# was a race against the archive. Worse, the Release pocket twice fell back to
# a revision OLDER than what this registry had already published, so repinning
# to what the suite carried would have been a downgrade no host would take.
# Upstream's own release is not subject to any of that.
#
# THE PIN IS A COMMIT AND THE ATTESTATION IS A SIGNATURE, which are different
# things and this package has both. The commit is upstream's own name for the
# tree and cannot move. The signature is somebody's endorsement of the bytes:
# node publishes SHASUMS256.txt covering the SOURCE tarball, signed by a
# release key, which is a stronger claim than the sibling uv packaging can
# make - there upstream signs only the binary release, so the commit is all
# there is. Both are checked below, and a disagreement between them fails the
# build rather than being packaged.
#
# NOTE THE TAG IS ANNOTATED. refs/tags/vX.Y.Z resolves to a tag OBJECT; only
# refs/tags/vX.Y.Z^{} gives the commit. Comparing the undereferenced id
# against a commit id fails every time and looks like a moved tag.
set -euo pipefail

UPSTREAM_GIT=https://github.com/nodejs/node.git
DIST=https://nodejs.org/dist
KEYS=https://raw.githubusercontent.com/nodejs/release-keys/main/keys
NPM=https://registry.npmjs.org

version="${1:?usage: $0 <upstream-version, e.g. 24.24.0+dfsg+~cs24.19.4>}"
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../.."
work="$(mktemp -d)"
trap 'chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' EXIT

# BOTH UPSTREAM VERSIONS COME OUT OF THE ONE STRING, so debian/changelog stays
# the only place either is written down. +dfsg says the tree is repacked and
# +~cs<v> names the component, which is this package's own convention and not
# something to restate here.
num='[0-9]+\.[0-9]+\.[0-9]+'
if [[ ! $version =~ ^(${num})\+dfsg\+~cs(${num})$ ]]; then
    echo "FATAL: cannot read both upstream versions out of '$version'." >&2
    echo "Expected <node>+dfsg+~cs<types-node>, e.g." >&2
    echo "  24.24.0+dfsg+~cs24.19.4" >&2
    exit 1
fi
node_ver="${BASH_REMATCH[1]}"
types_ver="${BASH_REMATCH[2]}"
echo "node ${node_ver}, @types/node ${types_ver}" >&2

read_pin() { # <file> - one value, comments and blank lines stripped
    sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$here/upstream/$1" \
        | tr -d '[:space:]'
}
commit="$(read_pin source-commit)"
keyfpr="$(read_pin node-release-key)"
integrity="$(read_pin types-node-integrity)"
printf '%s' "$commit" | grep -qE '^[0-9a-f]{40}$' || {
    echo "FATAL: upstream/source-commit is not a full commit id." >&2
    exit 1; }
printf '%s' "$keyfpr" | grep -qE '^[0-9A-F]{40}$' || {
    echo "FATAL: upstream/node-release-key is not a fingerprint." >&2
    exit 1; }
printf '%s' "$integrity" | grep -qE '^sha512-[A-Za-z0-9+/]+=*$' || {
    echo "FATAL: upstream/types-node-integrity is not an npm sha512." >&2
    exit 1; }

# Dated from debian/changelog, not 1970: dpkg-deb clamps mtimes DOWN to
# SOURCE_DATE_EPOCH and never raises one, so a 1970 tree ships 1970 files.
SOURCE_DATE_EPOCH="$(dpkg-parsechangelog -l "$here/changelog" -STimestamp)"
export SOURCE_DATE_EPOCH

pack() { # <directory under $work> <output>
    tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" -cf - "$1" | xz -T0 -c > "$2"
    echo "wrote $(basename "$2")" >&2
}

# ---------------------------------------------- node, signed and pinned ---
# A THROWAWAY KEYRING. Checking a signature must not leave node's release keys
# in whoever's gpg database ran the build; GNUPGHOME under $work goes with the
# trap above.
export GNUPGHOME="$work/gnupg"
mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"

echo "fetching node's release key ${keyfpr}" >&2
curl -fsS --retry 3 -o "$work/key.asc" "$KEYS/${keyfpr}.asc"
gpg --quiet --import "$work/key.asc"
# THE KEY MUST BE THE PINNED ONE. Fetching <fingerprint>.asc and trusting
# whatever comes back would let the path name a key and the key name itself -
# the fingerprint is recomputed from the imported material and compared.
got_fpr="$(gpg --with-colons --fingerprint \
    | awk -F: '/^fpr:/{print $10; exit}')"
if [ "$got_fpr" != "$keyfpr" ]; then
    echo "REFUSING: the fetched key is not the pinned one." >&2
    echo "  pinned: $keyfpr" >&2
    echo "  got:    $got_fpr" >&2
    exit 1
fi

echo "verifying SHASUMS256.txt for v${node_ver}" >&2
curl -fsS --retry 3 -o "$work/SHASUMS256.txt" \
    "$DIST/v${node_ver}/SHASUMS256.txt"
curl -fsS --retry 3 -o "$work/SHASUMS256.txt.sig" \
    "$DIST/v${node_ver}/SHASUMS256.txt.sig"
gpg --verify "$work/SHASUMS256.txt.sig" "$work/SHASUMS256.txt"

tarball="node-v${node_ver}.tar.xz"
echo "fetching ${tarball}" >&2
curl -fsS --retry 3 -o "$work/$tarball" "$DIST/v${node_ver}/$tarball"
# Checked against the manifest just verified, so the signature covers these
# bytes and not merely a file of the same name.
( cd "$work" && grep " ${tarball}\$" SHASUMS256.txt | sha256sum -c - )

echo "checking the tag still names the pinned commit" >&2
got="$(git ls-remote "$UPSTREAM_GIT" "refs/tags/v${node_ver}^{}" | cut -f1)"
if [ "$got" != "$commit" ]; then
    echo "REFUSING: tag v${node_ver} is not the pinned commit." >&2
    echo "  pinned: $commit" >&2
    echo "  found:  ${got:-<no such tag>}" >&2
    echo "Upstream moved the tag, or the version is wrong. Read the" >&2
    echo "difference before raising debian/upstream/source-commit." >&2
    exit 1
fi

# ------------------------------------------------------------- the repack ---
# DRIVEN FROM debian/copyright, never from a list restated here.
# Files-Excluded carries 39 entries and debian/rules builds against the
# system libuv, openssl, nghttp2, ngtcp2, brotli, cares, simdutf, sqlite
# and zlib in their place. A second copy of that list is a second thing
# to keep in step, and the two would
# drift silently - the build would still succeed while shipping an embedded
# copy the copyright file says is not there.
echo "repacking per debian/copyright's Files-Excluded" >&2
mk-origtargz --package nodejs --version "$version" \
    --copyright-file "$here/copyright" --compression xz --repack \
    --directory "$work" --rename "$work/$tarball" >&2
# mk-origtargz names its output for the package and version; unpack it back so
# the pristine-vs-repacked distinction cannot be confused further down.
repacked="$work/nodejs_${version}.orig.tar.xz"
test -f "$repacked" || { ls -l "$work" >&2
    echo "FATAL: mk-origtargz wrote no orig tarball." >&2; exit 1; }
mv "$repacked" "$out/nodejs_${version}.orig.tar.xz"
echo "wrote nodejs_${version}.orig.tar.xz" >&2

# ------------------------------------------ @types/node, the component ---
# PINNED BY ITS npm INTEGRITY, which is the sha512 the registry publishes for
# these exact bytes. npm also signs "<name>@<version>:<integrity>" with its
# registry key, so the integrity recorded here is the thing that signature
# covers - verifying the sum is therefore verifying what npm attested, without
# this script having to carry an ECDSA verification of its own.
echo "fetching @types/node ${types_ver}" >&2
curl -fsS --retry 3 -o "$work/types-node.tgz" \
    "$NPM/@types/node/-/node-${types_ver}.tgz"
want="${integrity#sha512-}"
have="$(openssl dgst -sha512 -binary "$work/types-node.tgz" \
    | openssl base64 -A)"
if [ "$have" != "$want" ]; then
    echo "REFUSING: @types/node ${types_ver} is not the pinned sum." >&2
    echo "  pinned: sha512-$want" >&2
    echo "  got:    sha512-$have" >&2
    exit 1
fi
mkdir -p "$work/types-node"
# npm tarballs put everything under package/; strip it so the tree matches
# what debian/nodejs.install.in and debian/rules expect at types-node/.
tar -xzf "$work/types-node.tgz" -C "$work/types-node" --strip-components=1
test -f "$work/types-node/package.json" || {
    echo "FATAL: no package.json in the component; debian/rules reads it." >&2
    exit 1; }
pack types-node "$out/nodejs_${version}.orig-types-node.tar.xz"
