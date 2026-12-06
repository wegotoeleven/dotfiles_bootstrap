#!/usr/bin/env bash
#
# Clones the dotfiles repo and checks out only the catalog items listed
# in this host's manifest. The checkout itself is done by the repo's own
# `make sync`, so this script only gets far enough to run it.
#
# DOTFILES_REPO_URL and DOTFILES_BRANCH override the repo and branch,
# for example to test a branch before it is merged.

set -euo pipefail

readonly REPO_URL="${DOTFILES_REPO_URL:-git@github.com:wegotoeleven/dotfiles.git}"
readonly BRANCH="${DOTFILES_BRANCH:-}"
readonly DEFAULT_DOTFILES_DIR="${HOME}/.dotfiles"

# Set by clone_dotfiles(); used in main() for the next-steps message.
DOTFILES_DIR=""

# File descriptor for interactive prompts (0 = stdin, 3 = /dev/tty).
# TTY_FD_OPENED tracks whether we opened /dev/tty so cleanup_prompt_fd()
# can close it.
PROMPT_FD=0
TTY_FD_OPENED=0

fatal() {
    echo "Fatal: ${*}" >&2
    exit 1
}

info() {
    echo "==> ${*}"
}

# Returns the normalised OS name: "macos" or "linux".
detect_os() {
    case "$(uname -s)" in
        Darwin*) echo "macos" ;;
        Linux*)  echo "linux" ;;
        *)       fatal "Unsupported OS: $(uname -s)." ;;
    esac
}

# Ensures git, make and python3 are available, installing Xcode Command
# Line Tools or Linux packages as needed. The dotfiles runner is Python
# driven by make.
# Args: $1 — OS name as returned by detect_os.
ensure_dependencies() {
    local os="${1}"

    if [[ "${os}" == "macos" ]]; then
        if ! xcode-select -p &>/dev/null; then
            info "Xcode Command Line Tools not found. Installing..."

            # softwareupdate works headlessly; xcode-select --install
            # requires a GUI. The sentinel causes softwareupdate to
            # surface the CLT package.
            local sentinel
            sentinel="/tmp/.com.apple.dt.CommandLineTools"
            sentinel+=".installondemand.in-progress"
            touch "${sentinel}"

            local pkg
            pkg=$(softwareupdate -l 2>/dev/null \
                | grep '\* Label: Command Line Tools' \
                | sed 's/.*Label: //' \
                | sort | tail -n 1)

            if [[ -z "${pkg}" ]]; then
                rm -f "${sentinel}"
                fatal "Could not find Command Line Tools in softwareupdate."
            fi

            info "Installing: ${pkg}"
            sudo softwareupdate -i "${pkg}" --verbose
            rm -f "${sentinel}"

            xcode-select -p &>/dev/null \
                || fatal "Xcode Command Line Tools installation failed."
            info "Xcode Command Line Tools installation complete."
        fi

    elif [[ "${os}" == "linux" ]]; then
        local missing=()
        local tool
        for tool in git make python3; do
            command -v "${tool}" &>/dev/null || missing+=("${tool}")
        done

        if [[ ${#missing[@]} -gt 0 ]]; then
            info "Installing: ${missing[*]}"
            # sudo only when not already root, so this also works in a
            # root shell without sudo, such as a fresh container.
            local sudo=()
            [[ "$(id -u)" -eq 0 ]] || sudo=(sudo)
            if command -v apt-get &>/dev/null; then
                "${sudo[@]}" apt-get update
                "${sudo[@]}" apt-get install -y "${missing[@]}"
            elif command -v dnf &>/dev/null; then
                "${sudo[@]}" dnf install -y "${missing[@]}"
            else
                fatal "Cannot install ${missing[*]} automatically;" \
                      "install them manually."
            fi
        fi
    fi

    local tool
    for tool in git make python3; do
        command -v "${tool}" &>/dev/null || fatal "${tool} not found."
    done
    info "Dependencies verified: git, make and python3 available."
}

# Returns this machine's short hostname, the name of its manifest. Uses
# uname rather than hostname, which minimal Linux installs can lack, and
# matches how the dotfiles Makefile works out HOST.
short_hostname() {
    uname -n | cut -d. -f1
}

# Opens /dev/tty as FD 3 if stdin is not a terminal (e.g. curl | bash).
setup_prompt_fd() {
    if [[ -t 0 ]]; then
        PROMPT_FD=0
    elif [[ -r /dev/tty ]]; then
        exec 3</dev/tty
        PROMPT_FD=3
        TTY_FD_OPENED=1
    else
        fatal "No interactive terminal detected; cannot prompt for input."
    fi
}

# Closes FD 3 if setup_prompt_fd() opened it.
cleanup_prompt_fd() {
    if [[ "${TTY_FD_OPENED}" -eq 1 ]]; then
        exec 3<&-
    fi
}

# Prompt the user for input and store the result in a named variable.
# Args: $1 — name of the variable to assign the result to.
#       $2 — prompt string.
prompt_read() {
    local __result_var="${1}"
    local __prompt="${2}"
    local __input=""

    printf "%s" "${__prompt}" >&2
    if [[ "${PROMPT_FD}" -eq 0 ]]; then
        read -r __input
    else
        read -r -u "${PROMPT_FD}" __input
    fi

    printf -v "${__result_var}" '%s' "${__input}"
}

# Returns 0 if $1 is a path safe to clone into (absent or empty directory).
# Args: $1 — target path (tilde expansion is applied).
check_directory() {
    local dir="${1/#\~/${HOME}}"

    [[ -e "${dir}" ]] || return 0

    if [[ ! -d "${dir}" ]]; then
        echo "Error: ${dir} exists but is not a directory." >&2
        return 1
    fi

    if [[ -n "$(ls -A "${dir}" 2>/dev/null)" ]]; then
        echo "Error: ${dir} exists and is not empty." >&2
        return 1
    fi

    return 0
}

# Clones the dotfiles repo with a sparse checkout of only the catalog
# items listed in this machine's manifest. Checks out just manifests and
# the runner first, then lets `make sync` set the rest from the manifest.
# Sets the DOTFILES_DIR global and changes the working directory on success.
clone_dotfiles() {
    local dotfiles_dir
    local prompt

    while true; do
        prompt="Where should dotfiles be cloned? [${DEFAULT_DOTFILES_DIR}]: "
        prompt_read dotfiles_dir "${prompt}"
        dotfiles_dir="${dotfiles_dir:-${DEFAULT_DOTFILES_DIR}}"
        check_directory "${dotfiles_dir}" && break
        echo "Please try again."
        echo
    done

    dotfiles_dir="${dotfiles_dir/#\~/${HOME}}"
    mkdir -p "$(dirname "${dotfiles_dir}")"

    local hostname
    hostname="$(short_hostname)"
    info "Host: ${hostname}"

    local clone_args=(--filter=blob:none --no-checkout)
    [[ -z "${BRANCH}" ]] || clone_args+=(--branch "${BRANCH}")

    info "Cloning dotfiles to ${dotfiles_dir}..."
    git clone "${clone_args[@]}" "${REPO_URL}" "${dotfiles_dir}"
    cd "${dotfiles_dir}" || fatal "Failed to cd to ${dotfiles_dir}."

    # Check out the manifests and the runner only, so we can verify this
    # host has a manifest and then run make. Cone mode always includes
    # the files at the top of the repo, such as the Makefile.
    info "Checking for manifest..."
    git sparse-checkout init --cone
    git sparse-checkout set manifests lib
    git checkout

    [[ -f "manifests/${hostname}" ]] \
        || fatal "No manifest found for host '${hostname}'." \
                 "Create manifests/${hostname} in the dotfiles repo first."

    # make sync reads the manifest, checks out its catalog items and the
    # dotbot submodule, and initialises submodules.
    make sync || fatal "make sync failed."

    echo
    info "Dotfiles cloned to ${dotfiles_dir}"
    DOTFILES_DIR="${dotfiles_dir}"
}

main() {
    info "Starting dotfiles bootstrap..."
    echo

    local detected_os
    detected_os="$(detect_os)"

    ensure_dependencies "${detected_os}"
    echo

    setup_prompt_fd
    trap cleanup_prompt_fd EXIT

    clone_dotfiles

    echo
    info "Bootstrap complete! Next steps:"
    echo "  cd ${DOTFILES_DIR:-${DEFAULT_DOTFILES_DIR}}"
    echo "  make all DRY_RUN=1   # preview everything"
    echo "  make all             # upgrade, install, link and configure"
}

main "$@"
