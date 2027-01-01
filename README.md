# evcore-zitadel

[![CI](https://github.com/evcorehq/evcore-zitadel/actions/workflows/ci.yml/badge.svg)](https://github.com/evcorehq/evcore-zitadel/actions/workflows/ci.yml)

`evcore-zitadel` is a Linux package that signs the users of
[EVCore](https://github.com/evcorehq/evcore) in. It holds the official program of
[Zitadel](https://zitadel.com/), without changes, and the settings that EVCore
needs.

You do not need this package when you have an OpenID Connect provider of your
own. EVCore works with
[each one that follows the standard](https://github.com/evcorehq/evcore/blob/main/docs/design.md#a-provider-of-your-own).

## Install

Install it together with `evcore` 0.4.0 or later. Get the packages for
amd64 or arm64 from the
[releases of evcore](https://github.com/evcorehq/evcore/releases) and the
[releases of evcore-zitadel](https://github.com/evcorehq/evcore-zitadel/releases):

```sh
sudo apt install ./evcore_*_linux_amd64.deb ./evcore-zitadel_*_amd64.deb
sudo dnf install ./evcore_*_linux_amd64.rpm ./evcore-zitadel-*.x86_64.rpm
```

The install prints the first password of the user `admin`. Sign in with it at
`http://localhost:8081`, the web site of EVCore. Its
[README](https://github.com/evcorehq/evcore#users-and-roles) says how to add
users, roles and programs.

## What it does on the host

- **One service**, `evcore-zitadel`, with a system user of its own.
  `evcore.target` starts and stops it with the rest of EVCore.
- **One database**, `evcore-zitadel`, in the PostgreSQL of EVCore. Only that
  system user can open it.
- **One closed port.** Zitadel listens on port `8083` of every address, and has
  no setting for it. A table of nftables, `evcore_zitadel`, drops what comes from
  another host. The web site of EVCore forwards the pages to the browser. The
  table comes back after a restart or a reload of `nftables.service`. After you
  stop that service or run `nft flush ruleset`, run
  `sudo systemctl reload evcore-zitadel`.
- **One project in Zitadel**, `EVCore`, with the roles `admin`, `operator` and
  `viewer`. `evcore-setup` puts what EVCore needs to know in
  `/etc/evcore/sign-in.env`.
- **Nothing goes to the maker of Zitadel.** The package turns its reports off.

A new user gets an account only from an administrator. A password has 15
characters or more. A user can add a second factor, and an administrator can
require one.

## Operate

| To | Do |
| --- | --- |
| Change a setting of Zitadel | Edit `/etc/evcore-zitadel/zitadel.env`, then `sudo evcore-setup` |
| Use a PostgreSQL of your own | Set `ZITADEL_DATABASE_POSTGRES_DSN` there, then `sudo evcore-setup`. The data does not move by itself |
| Give `admin` a new password | `sudo evcore-setup new-admin-password` |
| Read the log | `journalctl -u evcore-zitadel` |
| Back up | The database `evcore-zitadel`, and the folder `/var/opt/evcore/zitadel`. Without the key in that folder, nobody can read the secrets in the database |
| Upgrade | Install the new package. It brings the tables up to date, and keeps the users |
| Use another provider | Set `EVCORE_OIDC_ISSUER` in `/etc/evcore/evcore.env`, then `sudo evcore-setup`, which stops Zitadel |
| Remove | `sudo apt remove evcore-zitadel` or `sudo dnf remove evcore-zitadel`. The users stay in the database, and the keys in `/var/opt/evcore/zitadel` |

## Versions

A version such as `4.23.2-1` is the version of Zitadel and the number of the
package for it. The checksums of each release have a signature of
[cosign](https://github.com/sigstore/cosign):

```sh
cosign verify-blob checksums.txt --bundle checksums.txt.sigstore.json \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github.com/evcorehq/evcore-zitadel/'
sha256sum --check --ignore-missing checksums.txt
```

## Build

You need curl and [nfpm](https://nfpm.goreleaser.com/) v2.49.2, and Docker for the
test. The test also needs a package of `evcore`.

```sh
./build.sh   # the packages, in dist/
packaging/test/test-package.sh <evcore .deb> dist/*_amd64.deb
```

[AGENTS.md](AGENTS.md) has the rules for people and coding agents who change this
repository.

## License

The files of this repository have the licence [MIT](LICENSE), copyright Alexis
Sánchez. The program Zitadel in the packages has the licence
[AGPL-3.0](https://github.com/zitadel/zitadel/blob/main/LICENSE). Each package has
both texts and the address of the source in
`/usr/share/doc/evcore-zitadel/copyright`.
