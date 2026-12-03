#!/bin/sh
# Fresh database on every start, like the laravel-asm image, then Octane on FrankenPHP with 4 workers
# (OCTANE_WORKERS=4 is what Laravel's benchmark used on its 1-vCPU instance).
set -eu
cd /srv/bench
php artisan migrate:fresh --seed --force
exec php artisan octane:frankenphp --host=0.0.0.0 --port=8000 --workers="${OCTANE_WORKERS:-4}"
