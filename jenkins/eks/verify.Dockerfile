FROM maven:3.9-eclipse-temurin-17

RUN apt-get update \
    && apt-get install -y --no-install-recommends lua5.4 python3 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /source
COPY . .
