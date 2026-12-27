#!/bin/sh
# Print the JSON run config of the newest Strata server instance, so the
# widget can learn its host, port, API key and model name.
#
# Only two known Strata state directories are looked at:
#   1. ~/.strata/data/native-instances   (the Strata desktop app)
#   2. ~/.local/share/strata/install     (strata launch from the terminal)
# Nothing is written and nothing else is read.

for dir in "$HOME/.strata/data/native-instances" "$HOME/.local/share/strata/install"; do
    # Newest *.json in the directory first (ls -t sorts by modification time).
    found=$(ls -t "$dir"/*.json 2>/dev/null | head -1)
    if [ -n "$found" ]; then
        cat "$found"
        break
    fi
done
