# syntax=docker/dockerfile:1
# Laravel PHP on Octane + FrankenPHP, the configuration Laravel benchmarked against Laravel Rust.
#
#   composer create-project laravel/laravel, then app/patch.sh: laravel/octane with
#   octane:install --server=frankenphp, install:api plus GET /api/users/{user}, a 10-user seeder,
#   production .env, composer install --no-dev -o, php artisan optimize. php.ini-production, as the
#   FrankenPHP image's docs recommend for production.
FROM dunglas/frankenphp:1.14.1-php8.5-trixie
RUN install-php-extensions pcntl zip \
 && cp "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
ENV COMPOSER_ALLOW_SUPERUSER=1
WORKDIR /srv
RUN composer create-project laravel/laravel bench --prefer-dist --no-interaction
WORKDIR /srv/bench
COPY app/ /patch/
RUN sh /patch/patch.sh \
 && cp /patch/entrypoint.sh /usr/local/bin/laravel-bench-entrypoint \
 && chmod +x /usr/local/bin/laravel-bench-entrypoint \
 && { echo "php=$(php -r 'echo PHP_VERSION;')"; \
      echo "frankenphp=$(frankenphp version)"; \
      echo "laravel_framework=$(composer show laravel/framework | sed -n 's/^versions : \* //p')"; \
      echo "laravel_octane=$(composer show laravel/octane | sed -n 's/^versions : \* //p')"; \
      echo "php_ini=php.ini-production"; \
      echo "opcache=$(php -r 'echo function_exists("opcache_get_status") ? "loaded" : "missing";')"; \
      echo "composer=$(composer --version 2>/dev/null)"; } > /versions.txt \
 && cat /versions.txt
EXPOSE 8000
ENTRYPOINT ["laravel-bench-entrypoint"]
