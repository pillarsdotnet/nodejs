# `nodejs` — `backport` packaging

Ubuntu `tenacious`'s **`nodejs` 24.22.3** rebuilt for **resolute (26.04)** and
**`stonking` (26.10)**, and published to the `Forgejo` Debian registry.

## Why the source comes from the development series

It used to come from `stonking`, and resolute was the only target: resolute
ships 22.22.1 and `stonking` shipped the version being backported, so building
it there would only have shadowed the archive.

Stonking is still on **24.19.0**, and Node **24.22.1** and **24.22.3** were
security releases. Nothing newer than 24.19.0 exists in any released Ubuntu
suite, so following `stonking` means staying two security releases behind.
Tenacious (27.04, the development series) carries
`24.22.3+dfsg+~cs24.19.2-2ubuntu1`, which picks up both.

Taking it means **`stonking` is a target too**. Leaving it out would publish a
newer node for resolute than `stonking` has, and a host upgrading
resolute → `stonking` would move backwards. Checked with
`dpkg --compare-versions`:

```text
22.22.1+dfsg+~cs22.19.15-1ubuntu1                   < resolute's build
24.19.0+dfsg+~cs24.13.3-1ubuntu1                    < stonking's build
...2ubuntu1~ubuntu26.04~ppa1  <  ...2ubuntu1~ubuntu26.10~ppa1  <  ...2ubuntu1
```

The last of those is the point of the `~`: if a released suite ever ships
`24.22.3+dfsg+~cs24.19.2-2ubuntu1` itself, the archive wins and this
`backport` steps aside.

Retire this repository, rather than rebasing it, once both target series
ship a node 24 at least as new as `tenacious`'s.

## `2ubuntu1` adds a dependency this estate has to supply

Ubuntu's `2ubuntu1` makes `nodejs` depend on `node-amaro`, for TypeScript type
stripping, and neither target series carries it — so the build cannot resolve
its dependencies without help. The [`node-amaro`](../node-amaro) repository
publishes it to the registry, and `.forgejo/registry-upload` adds the registry
as an apt source _before_ build dependencies are resolved, which is what makes
a sibling's package visible here.

That repository republishes Ubuntu's binary rather than rebuilding it, and
explains why: the crate its build needs is a virtual `Provides` of
`librust-swc-core-dev` 77.1.2, and neither target carries a version that
provides it.

## This one carries real patches

Unlike the sibling [`libuv1`](../libuv1) and [`vips`](../vips) backports, which are
straight rebuilds, this packaging has a delta against Ubuntu's `2ubuntu1` —
**three changes in `debian/rules` and one in `debian/control`**. All four exist
because the same source has to build on an older series, or in a container.
**A rebase must carry them forward, not overwrite `debian/` with upstream's
packaging.**

### 1. Two http2 tests skipped

```make
# resolute's libnghttp2 1.68.0-2ubuntu0.2 (CVE-2026-58055) rejects these
# malformed requests with a session error, not the stream error expected
skipTests += parallel/test-http2-client-unescaped-path
skipTests += parallel/test-http2-multi-content-length
```

`Resolute`'s libnghttp2 carries a CVE fix that closes the session on these
malformed requests, where the tests expect a stream error. `~ppa2` failed to
build without this.

### 2. `minimatch` bundled from whichever entry point exists

```make
# node-minimatch 9.0.7 (26.10) ships index.cjs; 9.0.3 (26.04) has only
# dist/cjs/index.js. Bundle whichever entry point is installed.
esbuild --platform=node --bundle $(firstword $(wildcard \
  /usr/share/nodejs/minimatch/index.cjs \
  /usr/share/nodejs/minimatch/dist/cjs/index.js)) > deps/minimatch/index.js
```

`~ppa1` failed to build without this. Note it is written to work on **both**
series, so it does not need revisiting when resolute catches up.

### 3. test-net-boundsocket skipped

```make
# Docker sets net.ipv4.ip_unprivileged_port_start=0, so an unprivileged
# process in the build container CAN bind port 1.
skipTests += parallel/test-net-boundsocket
```

The test asserts that binding `127.0.0.1:1` raises `EACCES`, guarded only by
`process.getuid() !== 0`. The build runs as the unprivileged `builder` user,
which satisfies that guard, but Docker sets
`net.ipv4.ip_unprivileged_port_start=0` in every container, so the bind
succeeds and the assertion fails. Confirmed by reading the `sysctl` in an
`ubuntu:26.04` container, where it is `0`.

This one is **not** about the older series: it failed identically on
resolute and `stonking`, and it is why run #4 of 15 November failed on
24.19.0 as well. It is an artefact of building in a container, so it would
not reproduce on Launchpad.

### 4. The libbrotli-dev floor relaxed

```text
libbrotli-dev (>= 1.2.0-4.1)      upstream
libbrotli-dev (>= 1.2.0-3ubuntu0.1)   here
```

That floor is Debian saying "must carry the fix for CVE-2026-111497", which
`1.2.0-4.1` was a non-maintainer upload for. Ubuntu shipped the identical
`debian/patches/CVE-2026-111497.patch` through its own security pockets
instead — `1.2.0-3ubuntu0.1` on resolute, `1.2.0-4ubuntu0.1` on `stonking` —
and **both sort below `4.1`**, because a letter sorts before a dot in a `dpkg`
version. So the literal floor is unsatisfiable on either target series while
the fix is present on both, and the first build of 24.22.2 died on it with
nothing more informative than `mk-build-deps: Unable to install all build-dep
packages`.

This is a relaxation of a _security_ floor, so it is only safe while that
stays true. Before touching it, check both series again:

```sh
docker run --rm ubuntu:26.10 sh -c 'apt-get update -qq; apt-cache policy libbrotli-dev'
```

If a series ever lacks the CVE fix, raise the floor back and `backport` `brotli`
rather than building against a vulnerable library.

## What this repository contains

Only `debian/`. The upstream source is fetched at build time by
`debian/orig-source.sh`. Unpacked, the `nodejs` source is **252 MB**, so
committing it was never an option.

### Two upstreams, not one

The `nodejs` binary ships `@types/node`, which is `DefinitelyTyped` and is in
neither node's git tree nor its release tarball. Three things depend on it:
`debian/rules` reads `types-node/package.json` for `${types:Node}`,
`debian/nodejs.install.in` installs `types-node/*.d.ts`, and `debian/control`
declares `Provides: node-types-node` with that version. The `+~cs` part of
the version **is** that package's version. A single-tarball source therefore
fails at `dh_install`, forty minutes into a build, on a missing path.

### The pin is a commit; the attestation is a signature

These are different claims and this package makes both.

- **The commit** is upstream's own name for the tree and cannot move. A tag
  can, so `debian/orig-source.sh` resolves `refs/tags/vX.Y.Z^{}` and refuses
  if it is not the pinned commit. Note the tag is **annotated**: the
  bare ref names a tag object, not a commit, and recording that
  instead fails every build while reading like a moved tag.
- **The signature** is somebody's endorsement of the bytes. Node publishes
  `SHASUMS256.txt` covering the **source** tarball, signed by a release key.
  The sibling `uv` packaging cannot make this claim -- there upstream signs
  only the binary release -- which is why that one pins a commit alone.

The signing key's fingerprint is pinned in `debian/upstream/node-release-key`,
and the script recomputes the fingerprint from the imported key before
trusting it: fetching `<fingerprint>.asc` and believing whatever comes back
would let the file name its own key. Node rotates release keys, so a failure
there means reading their published list and raising the pin deliberately.

`@types/node` is pinned by the sha512 npm publishes. npm also signs
`<name>@<version>:<integrity>` with its registry key, so checking that sum
checks what npm attested.

### Why not Ubuntu's `.dsc` any more

It used to come from one, named in `.forgejo/upstream.conf`. Ubuntu drops a
superseded source from the pool the moment it is replaced, with no notice and
no pool index to read, so the pin **404'd three times in December alone** and
every new pin raced the archive. Twice the Release pocket had fallen back to a
revision **older** than what this registry had already published, so following
what the suite carried would have been a downgrade no host would take.

## The build is long, and runs unprivileged

Node's test suite is substantial and this job has no compiler cache. Treat a
timeout as a fact about the package rather than a fault in the pipeline.

`dpkg-buildpackage` runs as an unprivileged `builder` user: containers are root
by default and test suites object — `libuv`'s refuses outright, which failed the
sibling `backport`'s first build. `DEB_BUILD_OPTIONS=nocheck` would make a
timeout go away by not running the tests; that is a different thing from
fixing it.

`DEB_BUILD_OPTIONS=noautodbgsym` **is** set, which is a different case: it
skips nothing that proves anything. `libnode137-dbgsym` is about **1.5 GB**
(Ubuntu's own `.ddeb` for this version is 1532 MB), the registry's proxy
refuses a body that size with **HTTP 413**, and nothing installs debug
symbols from this registry. The sibling `libuv1` and `vips` backports do
publish theirs, which are a few megabytes. If node's are ever wanted, raise
the proxy's body limit first — dropping the flag on its own just restores
the 413 at the end of a 40-minute build.

## Rebasing onto a newer upstream

1. Find the new `.dsc` under
   <http://archive.ubuntu.com/ubuntu/pool/universe/n/nodejs/>.
2. Update `UPSTREAM_DSC` in `.forgejo/upstream.conf`.
3. **Diff upstream's `debian/rules` against this one** and re-apply the two
   patches above onto the new version. Do not copy upstream's `debian/`
   wholesale — that is right for the patch-free backports, and wrong here.
4. Check whether the target series have caught up. The source suite is
   whichever one has the newest `nodejs` 24; `BACKPORT_RELEASES` in
   `.forgejo/upstream.conf` and the matrix in
   `.forgejo/workflows/registry.yml` must agree, and must not leave a newer
   series building nothing while an older one gets a newer node.

Ubuntu, unlike Debian, keeps superseded versions in its pool, so a stale
`UPSTREAM_DSC` here is less likely to 404 than in the sibling repositories —
but the build still fails loudly if it does.

## Branches

- `main` — the packaging. CI builds from here.
- `github` — `main` with `.forgejo/` pruned from every commit, pushed to the
  read-only GitHub mirror. Generated; never commit to it.
