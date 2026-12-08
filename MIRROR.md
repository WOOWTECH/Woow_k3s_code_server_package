# Mirror provenance

This repository is a **read-only mirror** of the code-server cloud service that
runs on the WOOW PaaS platform. The source of truth is the internal Gitea
(`git-prod.woowtech.io`). Changes land there first, go through those repos'
review and prod approval gates, and are then synced here with
[`scripts/sync-from-gitea.sh`](scripts/sync-from-gitea.sh).

**Do not edit `chart/` or `image/` here** — the next sync overwrites them. Open
the change against the Gitea repositories instead.

**`PARITY_CONTRACT.md` is maintained here, not in Gitea.** The repo-root
contract is the k3s target's copy and its source of truth: no Gitea repository
has one (`paas-odoo-ci` and `woow-paas-charts` checked across all branches, tags
and history, 2026-11-18), and `scripts/sync-from-gitea.sh` never touches it.
Contract changes are PRs against this repository, opened the same day as the
podman and HA ones. The Gitea copy of this repository is a read-only mirror of
GitHub.

`validation/shared/omnigent-host/` is also mirrored from the same chart source
commit. `bash scripts/test-chart.sh` stages the original upstream directory
layout so every chart test, including canonical-kit comparison, runs without
editing the mirrored chart or accessing Gitea during CI.

## Current sync

Published PaaS image: `jcr-prod.woowtech.io/woow-paas-docker-local/code-server:20261208.0806@sha256:cb3623f70f04e9b79c0a65fc3deda46679b934944f294c7fa66464ba1056e9d9`
(4,320,394,602 bytes).

This image implements `PARITY_CONTRACT.md` 1.4 on the Podman `4.139.1-12` base below. Gitea source
PR [#904](https://git-prod.woowtech.io/woow-paas/paas-odoo-ci/pulls/904) is merged (merge commit `200aa361bad6`):
pi 1.7.0 and pi-acp 0.0.35 come from the base's `/opt/woow-pi`, Claude Code 2.1.331, Codex 0.172.0 with
codex-acp 2.12.1, pi `tuiMode: "regular"`, and pi-seed migrates `gpt-5.5` settings to `gpt-5.6-sol`.

Gitea Actions build [58002](https://git-prod.woowtech.io/woow-paas/paas-odoo-ci/actions/runs/58002)
built the merge commit. Approval [#960](https://git-prod.woowtech.io/woow-paas/paas-odoo-ci/issues/960)
and promotion [58011](https://git-prod.woowtech.io/woow-paas/paas-odoo-ci/actions/runs/58011) completed.
Promotion retags the candidate in the registry without rebuilding.

Checks on an owned k3s fixture with chart 0.1.13:

- Merge-commit candidate: an image-only change from `20261129.0523` on the same PVCs migrated the pi
  settings (`tuiMode`, `gpt-5.5` to `gpt-5.6-sol`), kept the data and was unchanged by a second restart;
  parity passed 79 rows with 0 failures. A fresh install also passed 79 rows with 0 failures. The skipped
  rows need a provider login, a browser or a public route.
- PR-head candidate (build 57857, `sha256:e4b024cb…`): the same checks, plus one chat each in the pi,
  Claude and Codex sidebars (over ACP and in a real browser, P31–P33), one Omnigent pi MCP refresh, and
  P25/P28 with a real login. The pi and Codex chats used an OpenAI API key (pi provider `openai`, model
  `gpt-5.6-sol`). pi's default ChatGPT-subscription path (`openai-codex`) was not chat-tested.

The previous image `20261129.0523@sha256:d6701dba2d830cb1f53ca475ce465ea6d8a7569ccbc8b9f69a7bd89e1a2fb39b`
(PR #839, approval #841, promotion 51704) added `bzip2` so Paseo's local speech models unpack.

Chart 0.1.13 replaces the stale contract-version labels with a link to this
repository's root `PARITY_CONTRACT.md` (Gitea [PR #361](https://git-prod.woowtech.io/woow-paas/woow-paas-charts/pulls/361)).
Its workload settings, application version and image defaults are unchanged.

The preceding chart 0.1.12 added a code-server-only `securityContext`
override, preserving the init container, cookie proxy and pod policies. Gitea
PR #332 is merged; publication run 40266 verified the chart in both Gitea Helm
and OCI registries. The chart OCI digest is
`sha256:d9fbaba022ef3ccd5426955fa47ae29d99065c93edae4dad2dd61739b542cf95`.
The identical `code-server-0.1.12.tgz` package has SHA-256
`fad8bd37e4103f94e9149111d5cc3d8b005ffe5cabb9f7f650d167424a722990`.

Deployment pin updates and installed-session acceptance are coordinated separately
from this source mirror. See [sandbox deployment requirements](image/security/codex/README.md)
for the host AppArmor/seccomp profiles needed where nested user namespaces are
restricted; image publication does not prove an unmodified HA Supervisor profile
works or that external MCP OAuth/service authorization is configured.

Latest acceptance documentation records the 2026-11-30 platform .48 deployment,
the aligned Code Server template and services 12/408 following the template again.
Their targets, pods, PVCs and Helm revisions stayed unchanged during the policy change.
The earlier Podman/HA store receipts, Codex/client failures and untested paths remain;
real-microphone acceptance is deferred. See [the shared acceptance record](image/docs/research/code-server-agent-connect-acceptance-20261126.md).
The documentation source is merged Gitea [PR #866](https://git-prod.woowtech.io/woow-paas/paas-odoo-ci/pulls/866).

<!-- BEGIN GENERATED: scripts/sync-from-gitea.sh -->
| Mirror path | Source repository | Source path | Commit |
|---|---|---|---|
| `chart/` | `woow-paas/woow-paas-charts` | `charts/code-server/` | `db8ce5e71c8d0df7670b18e80da4317380dd65e7` |
| `validation/shared/omnigent-host/` | `woow-paas/woow-paas-charts` | `shared/omnigent-host/` | `db8ce5e71c8d0df7670b18e80da4317380dd65e7` |
| `image/` | `woow-paas/paas-odoo-ci` | `code-server/` | `200aa361bad648c688fe6d623af6f01eadcf67c0` |

Base image (podman package, consumed by digest): `ghcr.io/woowtech/woow-code-server-amd64:4.139.1-12@sha256:1984a1ad1a491d6b304180b5f2bcf46fb089c846a67042dd75f3969ddfa66333`

Chart `0.1.13` / appVersion `4.139.1` — synced 2026-12-08 08:10 UTC.
<!-- END GENERATED -->

## Where each piece comes from

| Piece | Source | Published as |
|---|---|---|
| `chart/` | `woow-paas/woow-paas-charts` `charts/code-server/` | `oci://jcr-prod.woowtech.io/woow-paas-docker-local/code-server` (private) |
| `image/` | `woow-paas/paas-odoo-ci` `code-server/` (`build-code-server-image.yml`: build → verify → candidate tag → prod approval → promote) | `jcr-prod.woowtech.io/woow-paas-docker-local/code-server:<YYYYMMDD.HHMM>` (private) |
| base image | [`WOOWTECH/Woow_podman_code_server_package`](https://github.com/WOOWTECH/Woow_podman_code_server_package) → `ghcr.io/woowtech/woow-code-server-amd64`, copied byte-for-byte into jcr-prod by `paas-odoo-ci` `mirror-image.yml` | `jcr-prod.woowtech.io/woow-paas-docker-local/woow-code-server-amd64` (private) |

The PaaS image adds only what the cloud service needs on top of the podman
image: the pinned extensions moved into code-server's built-in extensions dir
(so the chart can keep runtime-installed extensions on the tenant volume), the
Traditional Chinese language pack, and the `omnigent` CLI. See
[`image/README.md`](image/README.md).

## How the PaaS platform uses it

- The platform (`odoo-addons/woow_paas_platform`, template `code-server`) pins the
  chart version and the image by `tag@sha256`, and injects the tenant's public
  URL as `codeServer.publicUrl` (its host becomes `--trusted-origins`).
- Each tenant instance gets its own namespace-scoped release, two PVCs
  (workspace 20 Gi, pi-data 5 Gi) and a Cloudflare-tunnel subdomain.
- **Login is code-server's own password login** — no username, no auth-proxy.
  The password lives in the chart Secret and is managed by the platform: shown
  once at launch, then reset or set by the tenant from the service page.
- Pi, Claude Code and Codex are built in (terminal and the ACP sidebar); optional
  Anthropic / OpenRouter keys and a Git token come from the service page.

## Resyncing

```bash
scripts/sync-from-gitea.sh                         # both repos at main
scripts/sync-from-gitea.sh <charts-ref> <ci-ref>
```

Needs read access to both Gitea repositories.

## History

The previous single-instance k3s package (chart `code-server` 0.1.0 with its own
cloudflared, code-server 4.135.0 + pi 0.83.0 — the `code-server` namespace behind
`code-server-woow-k3s.woowtech.io`) is preserved on the
[`legacy/k3s-single-instance`](../../tree/legacy/k3s-single-instance) branch and
the `legacy-v0.1.0` tag. On 2026-10-01 this repository became the mirror of the
PaaS cloud service (code-server 4.139.1, PARITY_CONTRACT 1.2).
