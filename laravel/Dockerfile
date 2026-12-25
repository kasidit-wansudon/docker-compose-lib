# Build context is the Laravel project, this file is docker/Dockerfile in it.

FROM php:8.5-fpm-alpine AS base
RUN apk add --no-cache --virtual .build $PHPIZE_DEPS \
	&& docker-php-ext-install -j"$(nproc)" pdo_mysql bcmath pcntl \
	&& pecl install redis \
	&& docker-php-ext-enable redis \
	&& apk del .build
RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"
COPY docker/php.ini "$PHP_INI_DIR/conf.d/zz-app.ini"
WORKDIR /var/www/html

FROM base AS vendor
RUN apk add --no-cache unzip
COPY --from=composer:2.11 /usr/bin/composer /usr/bin/composer
# Only these two files first: the packages are downloaded again only when they
# change.
COPY composer.json composer.lock ./
RUN composer install --no-dev --no-scripts --no-autoloader --no-interaction --prefer-dist
COPY . .
RUN composer dump-autoload --no-dev --optimize

# After vendor, because Tailwind reads the views of the framework.
FROM node:24-alpine AS assets
WORKDIR /app
COPY package*.json ./
RUN if [ -f package-lock.json ]; then npm ci; else npm install; fi
COPY --from=vendor /var/www/html ./
RUN npm run build

FROM base AS app
COPY --from=vendor /var/www/html ./
COPY --from=assets /app/public/build ./public/build
RUN ln -sfn ../storage/app/public public/storage \
	&& mkdir -p storage/app/public storage/framework/cache/data storage/framework/sessions storage/framework/views storage/logs bootstrap/cache \
	&& chown -R www-data:www-data storage bootstrap/cache
USER www-data

FROM nginx:1.30-alpine AS web
COPY docker/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=app /var/www/html/public /var/www/html/public
