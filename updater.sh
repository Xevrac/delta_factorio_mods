#!/bin/bash

# Copyright Delta Networks
# Author: Rhys

# Install to scripts, install script
# Start mod script

# jq 1.7.1, pinned and checked against the SHA-256 that jq publishes for this release
JQ_URL="https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-amd64"
JQ_SHA256="5942c9b0934e510ee61eb3e30273f1b3fe2590df93933a93d7c58b81d19c8ff5"

if [[ "${ENABLE_MODS}" == "1" ]]; then
    if ! command -v jq &> /dev/null; then
        if [ ! -f ./jq ] || ! echo "${JQ_SHA256}  ./jq" | sha256sum -c --status; then
            echo "[Mod Manager] Installing dependencies, please wait.."
            rm -f ./jq
            if curl -sSfL -o jq "$JQ_URL" && echo "${JQ_SHA256}  ./jq" | sha256sum -c --status; then
                chmod +x jq
                echo "[Mod Manager] Install complete, proceeding.."
            else
                rm -f ./jq
                echo "[Mod Manager] Error: jq failed its checksum. Mods are skipped this start."
            fi
        else
            echo "[Mod Manager] jq already downloaded, adding to PATH.."
        fi
        export PATH="$PATH:$(pwd)"
    else
        echo "[Mod Manager] Dependencies already installed, skipping installation."
    fi
fi

version="1.3.0"

if [[ "${ENABLE_MODS}" == "1" ]]; then
    echo "[Mod Manager] Daemon detects server mode is 1."
    echo "[Mod Manager] Mods enabled."
    echo "[Mod Manager] Starting Mod Manager $version."

    # Config
    username="${SERVER_USERNAME}"
    token="${SERVER_TOKEN}"
    DOWNLOAD_DIR="$(pwd)/mods"  # Use absolute path for DOWNLOAD_DIR

    # Input string of mod names (comma-separated)
    MOD_NAMES_STRING="${MOD_NAMES}"

    # Convert the comma-separated string into an array, keeping only valid mod names
    IFS=',' read -r -a requested <<< "$MOD_NAMES_STRING"
    mods=()
    for mod in "${requested[@]}"; do
        mod="${mod//[[:space:]]/}"
        if [[ -z "$mod" ]]; then
            continue
        elif [[ "$mod" =~ ^[A-Za-z0-9_-]{1,100}$ ]]; then
            mods+=("$mod")
        else
            echo "[Mod Manager] Skipping \"$mod\": not a valid mod name."
        fi
    done

    # The Factorio version the server runs (major.minor), so only releases built for it are downloaded
    factorio_version=$(./bin/x64/factorio --version 2>/dev/null | grep -oE '^Version: [0-9]+\.[0-9]+' | grep -oE '[0-9]+\.[0-9]+$')
    if [ -z "$factorio_version" ]; then
        echo "[Mod Manager] Warning: could not read the Factorio version; using each mod's newest release."
    else
        echo "[Mod Manager] Server runs Factorio $factorio_version."
    fi

    if ! command -v jq &>/dev/null; then
        echo "[Mod Manager] Error: jq is not available, so mods can't be checked. Skipping mods this start."
        mods=()
    fi

    # Function to check if a mod is already installed
    is_mod_installed() {
        mod_name=$1
        # Check if any folder in /mods/ starts with the mod name
        if [ -d "$DOWNLOAD_DIR/${mod_name}_"* ]; then
            return 0  # Mod is installed
        else
            return 1  # Mod is not installed
        fi
    }

    get_installed_version() {
        mod_name=$1
        # Find the mod folder and extract the version number
        mod_folder=$(ls -d "$DOWNLOAD_DIR/${mod_name}_"* 2>/dev/null)
        if [ -n "$mod_folder" ]; then
            echo "$mod_folder" | grep -oP '(?<=_)[0-9]+\.[0-9]+\.[0-9]+'
        else
            echo ""
        fi
    }

    # Function to add a mod to mod-list.json
    add_mod_to_list() {
        mod_name=$1
        mod_list_file="$DOWNLOAD_DIR/mod-list.json"

        # Create mod-list.json if it doesn't exist
        if [ ! -f "$mod_list_file" ]; then
            echo "[Mod Manager] Creating mod-list.json..."
            echo '{"mods": []}' > "$mod_list_file"
        fi

        # Check if the mod is already in the list
        if grep -q "\"name\": \"$mod_name\"" "$mod_list_file"; then
            echo "[Mod Manager] Mod $mod_name is already listed in mod-list.json."
        else
            echo "[Mod Manager] Adding $mod_name to mod-list.json..."

            # Use jq to add the mod to the list
            if command -v jq &>/dev/null; then
                # Use jq to add the mod entry
                jq --arg name "$mod_name" '.mods += [{"name": $name, "enabled": true}]' "$mod_list_file" > "$mod_list_file.tmp" && mv "$mod_list_file.tmp" "$mod_list_file"
            else
                # Fallback to sed if jq is not available
                # Ensure the JSON structure is valid
                if [ ! -s "$mod_list_file" ]; then
                    echo '{"mods": []}' > "$mod_list_file"
                fi
                # Add the mod entry
                sed -i '/"mods": \[/a \    {\n      "name": "'"$mod_name"'",\n      "enabled": true\n    },' "$mod_list_file"
                # Remove the trailing comma from the last entry
                sed -i ':a;N;$!ba;s/,\n\s*\n\s*]/ \n    ]/g' "$mod_list_file"
            fi

            echo "[Mod Manager] Mod $mod_name added to mod-list.json."
        fi
    }

    # Function to remove a mod from mod-list.json
    remove_mod_from_list() {
        mod_name=$1
        mod_list_file="$DOWNLOAD_DIR/mod-list.json"

        if [ -f "$mod_list_file" ]; then
            echo "[Mod Manager] Removing $mod_name from mod-list.json..."

            # Use jq to remove the mod entry
            if command -v jq &>/dev/null; then
                jq --arg name "$mod_name" 'del(.mods[] | select(.name == $name))' "$mod_list_file" > "$mod_list_file.tmp" && mv "$mod_list_file.tmp" "$mod_list_file"
            else
                # Fallback to sed if jq is not available
                sed -i "/\"name\": \"$mod_name\"/d" "$mod_list_file"
                # Clean up JSON structure
                sed -i ':a;N;$!ba;s/,\n\s*\]/ \n    ]/g' "$mod_list_file"
            fi

            echo "[Mod Manager] Mod $mod_name removed from mod-list.json."
        else
            echo "[Mod Manager] mod-list.json not found. Skipping removal of $mod_name."
        fi
    }

    # Function to remove unused mods
    remove_unused_mods() {
        echo "[Mod Manager] Checking for unused mods..."

        # List of files and folders to exclude from cleanup
        exclude_list=("mod-list.json" "mod-settings.dat")

        # Get the list of all installed mod folders (not just those with version numbers)
        installed_mod_folders=($(ls -d "$DOWNLOAD_DIR/"* 2>/dev/null | grep -vE "$(IFS="|"; echo "${exclude_list[*]}")"))

        for mod_folder in "${installed_mod_folders[@]}"; do
            # Extract the mod name from the folder name
            mod_name=$(basename "$mod_folder" | sed -E 's/_[0-9]+\.[0-9]+\.[0-9]+$//')  # Remove version suffix if present

            # Skip excluded files and folders
            if [[ " ${exclude_list[@]} " =~ " ${mod_name} " ]]; then
                echo "[Mod Manager] Skipping excluded mod/folder: $mod_name"
                continue
            fi

            # Check if the mod is still in the MOD_NAMES list
            if [[ ! " ${mods[@]} " =~ " ${mod_name} " ]]; then
                echo "[Mod Manager] Mod $mod_name is no longer in the list. Removing..."

                # Delete the mod folder
                if [ -d "$mod_folder" ]; then
                    echo "[Mod Manager] Deleting mod folder: $mod_folder"
                    rm -rf "$mod_folder"
                fi

                # Remove the mod from mod-list.json
                remove_mod_from_list "$mod_name"
            fi
        done

        echo "[Mod Manager] Mod cleanup complete."
    }

    download_latest_mod_version() {
        mod_name=$1
        echo "[Mod Manager] Fetching latest version for $mod_name..."

        # Fetch the mod details from the API
        if ! response=$(curl -sSf "https://mods.factorio.com/api/mods/$mod_name"); then
            echo "[Mod Manager] The Mod Portal has no mod called $mod_name, or couldn't be reached. Skipping."
            return 1
        fi

        # The newest release built for this server's Factorio version
        release=$(echo "$response" | jq -c --arg fv "$factorio_version" '[.releases[]? | select($fv == "" or .info_json.factorio_version == $fv)] | last // empty')
        if [ -z "$release" ]; then
            echo "[Mod Manager] $mod_name has no release for Factorio $factorio_version. Skipping."
            return 1
        fi
        latest_url=$(echo "$release" | jq -r '.download_url // empty')
        latest_date=$(echo "$release" | jq -r '.released_at // empty')
        latest_version=$(echo "$release" | jq -r '.version // empty')
        latest_sha1=$(echo "$release" | jq -r '.sha1 // empty')

        echo "[Mod Manager] Latest URL for $mod_name: $latest_url"
        echo "[Mod Manager] Latest release date for $mod_name: $latest_date"
        echo "[Mod Manager] Latest version for $mod_name: $latest_version"

        if [ -z "$latest_url" ]; then
            echo "[Mod Manager] No release found for $mod_name"
            return 1
        fi

        # Get the installed version (if any)
        installed_version=$(get_installed_version "$mod_name")

        if [ -n "$installed_version" ]; then
            echo "[Mod Manager] Installed version of $mod_name: $installed_version"
        else
            echo "[Mod Manager] Mod $mod_name is not installed."
        fi

        # Compare versions; the release for this Factorio version wins, including a move back to an older one
        if [[ "$installed_version" == "$latest_version" ]]; then
            echo "[Mod Manager] Mod $mod_name is already up to date (version $latest_version). Skipping download."
            return 0
        fi
        echo "[Mod Manager] Installing $mod_name $latest_version (installed: ${installed_version:-none})..."

        if [[ ! "$latest_url" =~ ^/download/[A-Za-z0-9_./-]+$ ]] || [[ ! "$latest_sha1" =~ ^[a-f0-9]{40}$ ]]; then
            echo "[Mod Manager] The Mod Portal gave an unexpected release for $mod_name. Skipping."
            return 1
        fi

        # Generate a unique file name for the downloaded archive
        file_name="${mod_name}_${latest_version}.zip"

        mkdir -p "$DOWNLOAD_DIR"
        cd "$DOWNLOAD_DIR" || return 1

        echo "[Mod Manager] Downloading $file_name..."
        # The account goes in the query string, as the Mod Portal requires, and is never printed
        if ! curl -sSfL -G -o "$file_name" --data-urlencode "username=$username" --data-urlencode "token=$token" "https://mods.factorio.com$latest_url"; then
            echo "[Mod Manager] Download of $mod_name failed. Check the factorio.com username and token. Skipping."
            rm -f "$file_name"
            cd - > /dev/null
            return 1
        fi
        if ! echo "$latest_sha1  $file_name" | sha1sum -c --status; then
            echo "[Mod Manager] $file_name failed its checksum. Deleted it and skipped $mod_name."
            rm -f "$file_name"
            cd - > /dev/null
            return 1
        fi

        # Delete the old version of the mod (if it exists), now that the new one has downloaded and checked out
        if [ -n "$installed_version" ]; then
            old_mod_folder="${mod_name}_${installed_version}"
            if [ -d "$old_mod_folder" ]; then
                echo "[Mod Manager] Deleting old version of $mod_name ($old_mod_folder)..."
                rm -rf "$old_mod_folder"
            fi
        fi

        # Extract the mod archive to the correct directory
        echo "[Mod Manager] Extracting $file_name to $DOWNLOAD_DIR..."
        unzip -o "$file_name" -d .

        # Delete the __MACOSX folder if it exists
        if [ -d "__MACOSX" ]; then
            echo "[Mod Manager] Deleting macOS metadata folder..."
            rm -rf "__MACOSX"
        fi

        # Delete the archive after extraction
        echo "[Mod Manager] Deleting archive $file_name..."
        rm "$file_name"

        # Rename the extracted directory to match the expected format
        extracted_dir=$(find . -maxdepth 1 -type d -name "${mod_name}_*" -printf '%f\n' -quit)
        if [ -n "$extracted_dir" ]; then
            expected_dir="${mod_name}_${latest_version}"
            if [ "$extracted_dir" != "$expected_dir" ]; then
                echo "[Mod Manager] Renaming $extracted_dir to $expected_dir..."
                mv "$extracted_dir" "$expected_dir"
            fi
        else
            echo "[Mod Manager] Warning: Could not find extracted directory for $mod_name."
        fi

        # Add the mod to mod-list.json
        add_mod_to_list "$mod_name"
    }

    # Remove unused mods
    remove_unused_mods

    # Process mods in the MOD_NAMES list
    for mod in "${mods[@]}"; do
        if is_mod_installed "$mod"; then
            echo "[Mod Manager] Mod $mod is installed. Checking for updates..."
            download_latest_mod_version "$mod"
        else
            echo "[Mod Manager] Mod $mod is not installed. Downloading latest version..."
            download_latest_mod_version "$mod"
        fi
    done

    if [[ "${ENABLE_MODS_DEBUG}" == "1" ]]; then
        # Debug Function
        echo "[Mod Manager - Debug] Username var: $username"
        echo "[Mod Manager - Debug] Token var: ${token:+(set, hidden)}"
        echo "[Mod Manager - Debug] DOWNLOAD_DIR var: $DOWNLOAD_DIR"
        echo "[Mod Manager - Debug] MOD_NAMES_STRING var: $MOD_NAMES_STRING"
        echo "[Mod Manager - Debug] API Response for $mod_name: $response"
        echo "[Mod Manager - Debug] Latest URL for $mod_name: $latest_url"
        echo "[Mod Manager - Debug] Download URL: https://mods.factorio.com$latest_url (account hidden)"
    else
        echo "[Mod Manager - Debug] Debug disabled, skipping.."
    fi
    
    echo "[Mod Manager] Mods loader functions complete."

else
    echo "[Mod Manager] Daemon detects server mode is 0."
    echo "[Mod Manager] Mods disabled, skipping.."
fi
