# AGENTS.md

This file is for people and coding agents who change `evcore-zitadel`.

| Path | What it holds |
| --- | --- |
| `versions.env` | The Zitadel in the package, its checksums, and the evcore of the test |
| `build.sh`, `nfpm.yaml` | How the packages are built |
| `packaging/zitadel.yaml` | The settings that EVCore needs |
| `packaging/first-start.yaml` | What Zitadel creates at the first start |
| `packaging/scripts/setup.sh` | What `evcore-setup` runs: database, keys, project, roles, settings of the CSMS |
| `packaging/scripts/api.sh` | The calls to the API of Zitadel: project, roles, administrator. The formula in [homebrew-tap](https://github.com/evcorehq/homebrew-tap) uses this file, `zitadel.yaml` and `first-start.yaml` too |
| `packaging/test/` | The install test, next to `evcore` on a clean host |

## Commands

| Command | What it does |
| --- | --- |
| `./build.sh` | Build the packages in `dist/` |
| `packaging/test/test-package.sh <evcore> <evcore-zitadel> [base image]` | Install, sign in, upgrade and remove. Needs Docker |
| `packaging/test/test-package-vm.sh <evcore .rpm> <evcore-zitadel .rpm>` | The same on a virtual machine with SELinux. Needs KVM |
| `packaging/check-version.sh` | Is there a later Zitadel? CI runs it each day |
| `shellcheck -x build.sh packaging/*.sh packaging/*/*.sh scripts/*.sh` | Lint the scripts |
| `npx markdownlint-cli@0.45.0 --config .markdownlint.json '**/*.md'` | Lint the Markdown files |

## A new version of Zitadel

1. Read its release notes.
2. Change `ZITADEL_VERSION` and the four checksums in `versions.env`. Take the
   checksums from `checksums.txt` of that release. Set `PACKAGE_RELEASE` to 1.
3. Add a section to `CHANGELOG.md` with the new version.
4. Run the install test. A new major version also needs a test of the upgrade
   from the last one.
5. After the merge, push a signed tag, such as `v4.23.2-1`. The workflow
   builds and publishes the release.

## Rules

- The package holds the official program, without changes. So the licence AGPL-3.0
  asks only for its text and the address of its source.
- `zitadel-setup` and `evcore-setup` belong together. Its commands, the file
  `/etc/evcore/sign-in.env` and the socket of PostgreSQL are the contract
  between the packages. Change both repositories when it changes.
- `zitadel-setup` can run any number of times, and keeps what exists.
- A secret goes through a pipe or a file, never through an argument.
- A change updates the README and a line under `Unreleased` in `CHANGELOG.md`, in
  the same pull request.
- **Branches** follow [Conventional Branch](https://conventionalbranch.org/).
- **Commits** follow
  [Conventional Commits](https://www.conventionalcommits.org/).
- **No AI attribution** in commits, issues, reviews or code comments.
- **Plain language** (ISO 24495-1): lead with the point, short sentences,
  active voice.
