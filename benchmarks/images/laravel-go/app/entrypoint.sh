#!/bin/sh
# Fresh database on every start, like the laravel-asm image, then serve on 0.0.0.0:8000.
set -eu
cd /srv/bench
./bench migrate:fresh --seed --force
exec ./bench
