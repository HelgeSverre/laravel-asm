# Toolchain image: GNU binutils (the reference assembler), make, curl and bash for the test suite,
# and the sqlite3 CLI, which the SQLite tests use as the referee.
FROM alpine:3.20
RUN apk add --no-cache binutils make curl bash coreutils sqlite
WORKDIR /app
# htpasswd, from apache2-utils: the bcrypt tests check our hashes against it, and its against ours.
RUN apk add --no-cache apache2-utils
