# what

a repo to demonstrate `direnv` `.envrc` file organization

The root `.envrc` exports `$direnv_root`, then sources fragments from
`.envrcs/`: two that rebuild `.gitignore` and create the untracked local
files from their tracked templates, then the secrets and user layers. A
fresh clone needs only `direnv allow`. `tests/test-fragments.sh` tests the
first two, the `direnv dotenv` step of `use_sops`, `.envrc.user.kenn` with a
stand-in `nix`, and `.envrc.kata` with a stand-in or refusing `sops_wrap`; with
`direnv` on PATH, and unless `FRAGMENT_TESTS_STUBS=1`, it loads each fragment over direnv's own stdlib. `tests/test-sops-exec.sh` tests the per-call secrets wrapper,
`.envrcs/sops-exec`; `tests/test-sops-dotenv-check.sh` tests
`.envrcs/sops-dotenv-check`.

It also holds the kenn-io toolkit flake, `nix/kenn/`: the seven kenn-io
CLIs (kata among them) and their pins. Move its pins with `bin/bump-kenn`;
`tests/test-bump-kenn.sh` guards it. What it enforces and why:
[`nix/kenn/README.md`](nix/kenn/README.md#rules). No fragment builds from
this copy yet: `.envrcs/.envrc.user.kenn` builds xorq-labs/devcontainer's
flake at the commit in `.envrcs/kenn.rev` (or at a per-user `KENN_REV`
override, which wins over it: [`.envrcs/README.md`](.envrcs/README.md#kenn)),
so a bump here reaches no direnv shell until that fragment is pointed at this
repo.

## three layers

| layer | file | holds |
|---|---|---|
| secrets | `.envrcs/.envrc.secrets` | shell: which sops bundles to decrypt |
| user | `.envrcs/.envrc.user` | per-user shell logic: which toolchain to bring up |
| local | `.envrcs/.env.local` | per-user, non-secret `KEY=value` |

Each is untracked and generated from a tracked `*.template`. The first two
are created automatically on `direnv allow`; the third is copied by hand,
because its template offers mutually exclusive strategies to choose between.

Plaintext secret sources are never committed; sops-encrypted bundles are.

So that `direnv allow` really is all a fresh clone needs, the demo bundle is
encrypted to a throwaway age key committed beside it — see
[the demo key](.envrcs/README.md#the-committed-demo-key). Real bundles are
encrypted to their real recipients, whose private keys stay out of the repo.

Adopting this layout in another repo? Start at
[Adopting this layout](.envrcs/README.md#adopting-this-layout-in-another-repo)
— what to copy, the prerequisites, and the `.gitignore` edges, including
why the ignore rules have to go in before the first `direnv allow`.

See [`.envrcs/README.md`](.envrcs/README.md) for the fragment-by-fragment
reference — auto-create rules and how to disable a fragment, the sops
helpers, path conventions, and the concatenated-bundle design.

## merging

PRs are squash-merged, the only method the repo allows. The squash title
defaults to the PR title and the message to the PR body, so the body is what
lands on main; the branch's commit messages do not. CI runs only the kenn
workflow ([CI](#ci)): before merging, run `bash tests/test-fragments.sh`,
`bash tests/test-sops-exec.sh` and `bash tests/test-sops-dotenv-check.sh` on
the head with main merged in. A pass says nothing about `.envrc` or the uv,
flake and nix-config fragments; nothing about a real `nix` build or a real
wrapped kata call; and nothing about `.envrc.sops` beyond the `direnv dotenv`
step of `use_sops` and `sops_wrap`'s missing-bundle refusal, which
`.envrc.kata` reaches.

## CI

[`.github/workflows/kenn.yml`](.github/workflows/kenn.yml) is the only
workflow. It runs `bin/bump-kenn --verify`, which re-derives every committed
release pin in `nix/kenn` from upstream's published checksum manifests, and
`tests/test-bump-kenn.sh`, on pull requests and on pushes to main that change
a path it lists. It also runs `tests/test-kenn-ci-trigger-paths.sh`, which
derives what those commands read and fails on any of it the paths miss; its
header says which spellings it can see. If any of `nix/kenn/update.py`,
`bin/bump-kenn` and `tests/test-bump-kenn.sh` is missing, the workflow fails.
`--verify` checks the release pins in `nix/kenn/sources.json` and does not
read the source-build pins (`source-builds.json`, `source-build.nix`, `bun/`).

Unguarded, by decision: there is no scheduled run. Upstream kenn-io has
replaced assets on releases it had already published
([xorq-labs/devcontainer#155](https://github.com/xorq-labs/devcontainer/pull/155)
found all 14 darwin hashes rotted that way), and nothing here
notices until the next pull request that touches the kenn paths, where it
shows up as a red `--verify` that the pull request did not cause. Also not
run: `bin/bump-kenn --source --verify`, which rebuilds the source-build pins
and needs nix; run it by hand for a change to them.
