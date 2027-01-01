#!/usr/bin/env bash

set -eux -o pipefail

# Routes through the optional CI CORS proxy cache when CORS_PROXY_URL is set.
. "$(dirname "$0")/../cors-proxy-url.bash"

mkdir -p $(dirname $0)/../../data

cd $(dirname $0)/../../data

# `wget -nv` / `unar -q`: without a terminal wget still prints a dot-progress
# line per 50 KiB and unar names every file it extracts, which is thousands of
# lines of CI log for one archive. Errors and the final summary still print.
if [ ! -f Ib107.zip ] ; then
    wget -nv -O Ib107.zip "$(proxied_url "https://archive.org/download/ib107/Ib107.zip")"
fi

if [ ! -d Ib ] ; then
    # The archive keeps the whole game under a Data/ prefix (the English
    # fan-translation layout), in a top-level Ib107/ folder: rename it so
    # the game directory is data/Ib/Data, with RPG_RT.ldb / RPG_RT.lmt /
    # RPG_RT.exe and 146 Map*.lmu files.
    unar -q -e cp932 Ib107.zip
    mv Ib107 Ib
fi
