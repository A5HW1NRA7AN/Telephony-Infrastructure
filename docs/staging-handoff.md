# Telephony staging handoff

Build from `Centre-for-Open-Societal-Systems/Telephony-Service`, branch `staging`.
The reviewed commit is `27446ada0ca0112bc3a01cd14d41e3420f9695e8`.
Use your staging Jenkins, image registry, infrastructure, and secret store.
[Source branch](https://github.com/Centre-for-Open-Societal-Systems/Telephony-Service/tree/staging)

## Components and environment

| Component | Build or provision | Environment variables |
| --- | --- | --- |
| FreeSWITCH | `freeswitch/Dockerfile` | `EXTERNAL_IP` (staging SIP gateway public IP), `ESL_LISTEN_IP`, `FREESWITCH_ESL_PASSWORD`, `RECORDING_UPLOAD_TOKEN`, `RECORDING_RELAY_URL` (internal lead-service URL), `RECORDING_SPOOL_DIR=/var/lib/telephony/recordings` |
| Event publisher | `service/event-publisher/Dockerfile` | `FREESWITCH_ESL_HOST`, `FREESWITCH_ESL_PORT=8021`, `FREESWITCH_ESL_PASSWORD`, `LEAD_SERVICE_URL` (e.g. `http://lead-service:8080`), `ESL_SPOOL_DIR=/var/lib/telephony/events` |
| Lead service | `service/lead-service/Dockerfile` | `DB_URL` (PostgreSQL JDBC URL), `DB_USER`, `DB_PASSWORD`, `RECORDING_UPLOAD_TOKEN`, `LEAD_REGISTRY_URL`, `GRIEVANCE_REGISTRY_URL` |
| PostgreSQL | Dedicated staging database. PostgreSQL 16 is the tested baseline. | If using the PostgreSQL container, set `POSTGRES_DB`, `POSTGRES_USER`, and `POSTGRES_PASSWORD` to match the lead service connection. |

Generate fresh staging secrets. Share the ESL password between FreeSWITCH and
the publisher, and the upload token between FreeSWITCH and the lead service.
Persist the database and both spools. Give the lead service writable temporary
space for multipart uploads.

## Staging inputs

- `LEAD_REGISTRY_URL` is the full staging URL ending in `/leads/v1/initiate` (JSON).
- `GRIEVANCE_REGISTRY_URL` is the full staging URL ending in `/grievance/v1/create` (multipart WAV).
- If the endpoints require API keys, set `LEAD_REGISTRY_API_KEY_HEADER` and `LEAD_REGISTRY_API_KEY_VALUE`, and the equivalent `GRIEVANCE_REGISTRY_API_KEY_HEADER` and `GRIEVANCE_REGISTRY_API_KEY_VALUE` for grievances.
- Use a staging test number and the carrier's SIP and RTP source ranges. Allow SIP on `5060` TCP/UDP and RTP on UDP `16384–32768` using those ranges. Keep ESL `8021`, HTTP services, and PostgreSQL private. Use loopback for ESL if FreeSWITCH and the publisher share a network namespace, or a private FreeSWITCH address if they run separately.

## First deployment

1. Start PostgreSQL and the lead service. Confirm Flyway migrations and HTTP readiness.
2. Start FreeSWITCH and the publisher. Confirm SIP readiness and the publisher's ESL subscription.
3. Make test calls and verify audio, keypad input, a lead or callback, and a grievance recording accepted by the downstream API.

CI should run both Maven suites, the IVR Lua and Python tests, and the prompt validator. If the publisher's ESL test fails intermittently, see the timing fix in [`develop` at `138fd97`](https://github.com/Centre-for-Open-Societal-Systems/Telephony-Service/blob/138fd97665426ec711fbf7a97902dd1a124dc28d/service/event-publisher/src/test/java/com/telephony/event/server/InboundEslConnectionTest.java).

[Setup and tests](https://github.com/Centre-for-Open-Societal-Systems/Telephony-Service/blob/27446ada0ca0112bc3a01cd14d41e3420f9695e8/SETUP.md) · [Downstream API contract](https://github.com/Centre-for-Open-Societal-Systems/Telephony-Service/blob/27446ada0ca0112bc3a01cd14d41e3420f9695e8/docs/central-lead-api.md)
