#!/usr/bin/env bash
set -euo pipefail

: "${CI_RUN_ID:?Set CI_RUN_ID}"
prefix="telephony-ci-${CI_RUN_ID}"
network="${prefix}-net"
postgres_image=postgres:16-alpine
test_password=telephony-ci-db
esl_password=telephony-ci-esl
relay_token=telephony-ci-relay

wait_for() {
    local description=$1
    shift
    for ((attempt = 1; attempt <= 60; attempt++)); do
        if "$@" >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
    done
    printf 'Timed out waiting for %s\n' "$description" >&2
    return 1
}

publisher_observing() {
    docker logs "${prefix}-publisher" 2>&1 | grep -F 'observing channel events' >/dev/null
}

finish() {
    local result=$?
    if ((result != 0)); then
        for service in postgres lead switch publisher; do
            if docker inspect "${prefix}-${service}" >/dev/null 2>&1; then
                docker logs --tail 60 "${prefix}-${service}" || true
            fi
        done
    fi

    mkdir -p test-results/{event-publisher,lead-service}
    for service in event-publisher lead-service; do
        docker cp "${prefix}-tests:/source/service/${service}/target/surefire-reports/." \
            "test-results/${service}/" 2>/dev/null || true
    done

    docker rm -fv "${prefix}-tests" "${prefix}-publisher" "${prefix}-switch" \
        "${prefix}-lead" "${prefix}-postgres" >/dev/null 2>&1 || true
    docker network rm "$network" >/dev/null 2>&1 || true
    docker image rm "${prefix}-verify" >/dev/null 2>&1 || true
}
trap finish EXIT

docker network create "$network" >/dev/null
docker run -d --name "${prefix}-postgres" --network "$network" --network-alias postgres \
    -e POSTGRES_DB=telephony_test -e POSTGRES_USER=telephony_test \
    -e "POSTGRES_PASSWORD=$test_password" "$postgres_image" >/dev/null
wait_for PostgreSQL docker exec "${prefix}-postgres" pg_isready -h 127.0.0.1 -U telephony_test

# Send the Git checkout as a build context. Jenkins and its Docker daemon
# have different filesystem namespaces when using the host Docker socket.
docker build --platform linux/amd64 -f jenkins/eks/verify.Dockerfile -t "${prefix}-verify" app
docker run --platform linux/amd64 --name "${prefix}-tests" --network "$network" \
    -e TEST_DATABASE_URL=jdbc:postgresql://postgres:5432/telephony_test \
    -e TEST_DATABASE_USER=telephony_test -e "TEST_DATABASE_PASSWORD=$test_password" \
    "${prefix}-verify" sh -ec '
        mvn -B -ntp -f service/event-publisher/pom.xml -DargLine=-Djdk.attach.allowAttachSelf=true verify
        mvn -B -ntp -f service/lead-service/pom.xml -DargLine=-Djdk.attach.allowAttachSelf=true verify
        lua5.4 freeswitch/tests/call_flow_test.lua
        python3 -m unittest discover -s freeswitch/tests -v
        python3 freeswitch/tools/validate_assets.py
    '

for service in lead-service event-publisher; do
    docker build --platform linux/amd64 -t "${prefix}:${service}" "app/service/${service}"
done
docker build --platform linux/amd64 -t "${prefix}:freeswitch" app/freeswitch

docker run -d --platform linux/amd64 --name "${prefix}-lead" --network "$network" --network-alias lead-service \
    -e DB_URL=jdbc:postgresql://postgres:5432/telephony_test -e DB_USER=telephony_test \
    -e "DB_PASSWORD=$test_password" -e "RECORDING_UPLOAD_TOKEN=$relay_token" \
    "${prefix}:lead-service" >/dev/null
wait_for lead-service docker exec "${prefix}-lead" wget -q -O /dev/null http://127.0.0.1:8080/actuator/health/readiness

docker run -d --platform linux/amd64 --name "${prefix}-switch" --network "$network" \
    -e EXTERNAL_IP=192.0.2.10 -e ESL_LISTEN_IP=127.0.0.1 \
    -e "FREESWITCH_ESL_PASSWORD=$esl_password" -e "RECORDING_UPLOAD_TOKEN=$relay_token" \
    "${prefix}:freeswitch" >/dev/null
wait_for FreeSWITCH docker exec "${prefix}-switch" sh -ec \
    'fs_cli -p "$FREESWITCH_ESL_PASSWORD" -x status | grep -q "^UP"'
wait_for 'FreeSWITCH SIP profile' docker exec "${prefix}-switch" sh -ec \
    'fs_cli -p "$FREESWITCH_ESL_PASSWORD" -x "sofia status" | grep -E "^[[:space:]]*external[[:space:]].*RUNNING"'

docker run -d --platform linux/amd64 --name "${prefix}-publisher" --network "container:${prefix}-switch" \
    -e SERVER_ADDRESS=127.0.0.1 -e SERVER_PORT=18082 \
    -e FREESWITCH_ESL_HOST=127.0.0.1 -e "FREESWITCH_ESL_PASSWORD=$esl_password" \
    -e LEAD_SERVICE_URL=http://lead-service:8080 -e ESL_SPOOL_DIR=/var/lib/telephony/events \
    "${prefix}:event-publisher" >/dev/null
wait_for event-publisher docker exec "${prefix}-publisher" wget -q -O /dev/null http://127.0.0.1:18082/actuator/health/readiness
wait_for 'ESL subscription' publisher_observing
