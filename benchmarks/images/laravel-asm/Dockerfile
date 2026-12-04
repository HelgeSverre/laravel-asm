# syntax=docker/dockerfile:1
# laravel-asm: FROM scratch, holding build/armtisan (stripped, as the production image and Laravel
# Go's -s -w build are), a storage/ tree and a static entrypoint
# (entrypoint.s) that runs `armtisan migrate:fresh --seed` and then `armtisan serve`.
#
# The binary comes from `./armtisan build`, passed in as a named build context:
#   docker build --build-context armtisan=build -t laravel-bench-asm benchmarks/images/laravel-asm
FROM alpine:3.20 AS entrypoint
RUN apk add --no-cache binutils
COPY entrypoint.s /src/entrypoint.s
COPY --from=armtisan armtisan /src/armtisan
RUN as -o /src/entrypoint.o /src/entrypoint.s \
 && mkdir -p /out/app/storage/database /out/app/storage/framework/sessions /out/app/storage/logs \
 && ld -static -s -o /out/entrypoint /src/entrypoint.o \
 && strip -o /out/app/armtisan /src/armtisan \
 && { echo "binutils=$(as --version | head -1)"; \
      echo "armtisan_bytes=$(wc -c < /src/armtisan)"; \
      echo "armtisan_sha256=$(sha256sum /src/armtisan | cut -d' ' -f1)"; \
      echo "armtisan_stripped_bytes=$(wc -c < /out/app/armtisan)"; \
      echo "entrypoint_bytes=$(wc -c < /out/entrypoint)"; } > /out/versions.txt \
 && cat /out/versions.txt

FROM scratch
COPY --from=entrypoint /out/ /
WORKDIR /app
ENV PORT=8000
EXPOSE 8000
ENTRYPOINT ["/entrypoint"]
