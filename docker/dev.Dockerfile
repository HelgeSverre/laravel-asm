# Toolchain image: GNU binutils (the reference assembler), make, curl and bash for the test suite,
# the sqlite3 CLI, which the SQLite tests use as the referee, and htpasswd (apache2-utils), which
# the bcrypt tests check hashes against in both directions.
FROM alpine:3.20
RUN apk add --no-cache binutils make curl bash coreutils sqlite apache2-utils
WORKDIR /app
