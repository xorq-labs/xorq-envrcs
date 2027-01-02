# what

a repo to demonstrate `direnv` `.envrc` file organization

The root `.envrc` exports `$direnv_root`, then sources fragments from
`.envrcs/`: two that rebuild `.gitignore` and create the untracked local
files from their tracked templates, then the secrets and user layers. A
fresh clone needs only `direnv allow`. `tests/test-fragments.sh` tests the
first two and the `direnv dotenv` step of `use_sops`; `tests/test-sops-exec.sh` tests the per-call secrets wrapper,
`.envrcs/sops-exec`; `tests/test-sops-dotenv-check.sh` tests
`.envrcs/sops-dotenv-check`.

It also holds the kenn-io toolkit flake, `nix/kenn/`: the seven kenn-io
CLIs (kata among them) and their pins. Move its pins with `bin/bump-kenn`;
`tests/test-bump-kenn.sh` guards it. What it enforces and why:
[`nix/kenn/README.md`](nix/kenn/README.md#rules). No fragment builds from
this copy yet: `.envrcs/.envrc.user.kenn` builds xorq-labs/devcontainer's
flake at the commit in `.envrcs/kenn.rev`, so a bump here reaches no direnv
shell until that fragment is pointed at this repo.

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
lands on main; the branch's commit messages do not. No CI runs: before merging,
run `bash tests/test-fragments.sh`, `bash tests/test-sops-exec.sh`,
`bash tests/test-sops-dotenv-check.sh` and `bash tests/test-bump-kenn.sh` on
the head with main merged in. For a change under `nix/kenn/` or to
`bin/bump-kenn`, also run `bin/bump-kenn --verify`, which checks the release
pins in `nix/kenn/sources.json` and does not read the source-build pins
(`source-builds.json`, `source-build.nix`, `bun/`); those are checked by
`bin/bump-kenn --source --verify`, which rebuilds each tool with nix. A
pass says nothing about `.envrc` or the other fragments, `.envrc.kata`
included, nor about `.envrc.sops` beyond the `direnv dotenv` step of
`use_sops`.
