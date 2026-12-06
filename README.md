# dotfiles_bootstrap

Bootstraps a new machine by cloning and sparsely checking out dotfiles.

## Installation

```bash
curl -fsSL https://raw.githubusercontent.com/wegotoeleven/dotfiles_bootstrap/main/bootstrap.sh | bash
```
It installs git, make and python3 if they are missing, clones the repository, checks out the manifests and the runner, then runs the repository's own `make sync` to check out this host's catalog items. The host is the first part of `uname -n`, and it must have a manifest in the repository.

To bootstrap from another branch or repository, for example to test a branch before it is merged, set `DOTFILES_BRANCH` or `DOTFILES_REPO_URL`:

```bash
curl -fsSL https://raw.githubusercontent.com/wegotoeleven/dotfiles_bootstrap/main/bootstrap.sh | DOTFILES_BRANCH=<branch> bash
```
