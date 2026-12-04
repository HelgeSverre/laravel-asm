# Production image: one static binary, a seeded database, nothing else.
#   docker build --platform linux/arm64 -t laravel-asm .
#   docker run --rm -p 8000:8000 laravel-asm
FROM --platform=linux/arm64 alpine:3.20 AS build
RUN apk add --no-cache binutils make
WORKDIR /src
COPY . .
RUN make -s -j"$(nproc)" && strip -o /armtisan build/armtisan \
 && mkdir -p /app/storage/database /app/storage/framework/sessions /app/storage/framework/cache /app/storage/logs \
 && cd /app && /armtisan migrate:fresh --seed

FROM scratch
COPY --from=build /armtisan /armtisan
COPY --from=build /app /app
WORKDIR /app
ENV PORT=8000 APP_NAME=laravel-asm
EXPOSE 8000
ENTRYPOINT ["/armtisan"]
CMD ["serve"]
