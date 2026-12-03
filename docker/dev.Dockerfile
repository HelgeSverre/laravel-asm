# Toolchain image: GNU binutils (the reference assembler), make, curl and bash for the test suite.
FROM alpine:3.20
RUN apk add --no-cache binutils make curl bash coreutils
WORKDIR /app
