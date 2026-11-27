#!/bin/zsh
# script type: Workspace One Custom attribute script
# Attribute Name: Rosetta
# Purpose: ensure Rosetta 2 is installed on Silicon M1 Macs and report status

# get the CPU architecture to determine Mac is Intel or Silicone M1 (arm64)
arch=$(/usr/bin/arch)

# are we running on Silicon M1
if [[ "$arch" == "arm64" ]]; then

    # Check for Rosetta 2 "oahd" process. If not found,
    # perform a non-interactive install of Rosetta.
    if /usr/bin/pgrep oahd >/dev/null 2>&1; then
        echo "Rosetta is running"
    else
        /usr/local/bin/hubcli notify -t "Installing Rosetta" -s "to support non-Universal (Intel) apps" -i "This is needed only once."
        # install in subshell and suppress stdout and stderr
        ( /usr/sbin/softwareupdate --install-rosetta --agree-to-license ) > /dev/null 2>&1
        install_result=$?
        # check install went as planned
        if [[ $install_result != 0 ]]; then
            echo "Rosetta install failed - exit code: $install_result"
            /usr/local/bin/hubcli notify -t "Rosetta install failed" -s "Please contact IT support!" -i "softwareupdate exit code: $install_result"
        else
            echo "Rosetta install done"
            /usr/local/bin/hubcli notify -t "Rosetta install done" -s "You can now run Intel apps" -i "developers are advised to produce Universal apps instead"
            if ! /usr/bin/pgrep oahd >/dev/null 2>&1; then
                echo "Rosetta is NOT running!"
            fi
        fi
    fi
else
    echo "Rosetta n/a on this Mac architecture"
fi
