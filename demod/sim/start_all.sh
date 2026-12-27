#!/bin/sh
# start_model.py over the modes that matter, with and without pilots
cd "$(dirname "$0")"; python3 start_model.py 6 -2.35 4 -2.35 18 1 142 6.5 56 8 66 11 "$@"
