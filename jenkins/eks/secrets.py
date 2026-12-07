"""Build Kubernetes secrets from the Jenkins environment without printing credentials."""

import base64
import json
import os
import re
import sys
from urllib.parse import urlsplit


def required(name):
    value = os.environ.get(name, "")
    if not value.strip() or value == "UNCONFIGURED":
        raise SystemExit(f"Configure {name} in Jenkins before deploying.")
    return value


def destination(name, endpoint):
    url_key = f"{name}_URL"
    url = required(f"TELEPHONY_EKS_{url_key}")
    parsed = urlsplit(url)
    if (
        parsed.scheme not in ("http", "https")
        or not parsed.hostname
        or parsed.username
        or parsed.password
        or parsed.fragment
        or not parsed.path.endswith(endpoint)
    ):
        raise SystemExit(f"TELEPHONY_EKS_{url_key} must be a full HTTP(S) URL for {endpoint}.")
    header_key = f"{name}_API_KEY_HEADER"
    value_key = f"{name}_API_KEY_VALUE"
    header = os.environ.get(f"TELEPHONY_EKS_{header_key}", "").strip()
    return {url_key: url, header_key: header, value_key: required(value_key) if header else ""}


def runtime():
    esl_password = required("ESL_PASS")
    upload_token = required("UPLOAD_TOKEN")
    if not re.fullmatch(r"[A-Za-z0-9._~-]+", esl_password):
        raise SystemExit("Use an ESL password with letters, digits, or ._~- characters.")
    if not re.fullmatch(r"[A-Za-z0-9._~+/-]+=*", upload_token):
        raise SystemExit("Use a recording upload token accepted in an HTTP Bearer header.")

    return {
        "postgres-password": required("PG_PASS"),
        "esl-password": esl_password,
        "recording-upload-token": upload_token,
    }


def destinations():
    return {
        **destination("LEAD_REGISTRY", "/leads/v1/initiate"),
        **destination("GRIEVANCE_REGISTRY", "/grievance/v1/create"),
    }


def main():
    kind, name = sys.argv[1:]
    values = {"runtime": runtime, "destinations": destinations}[kind]()
    json.dump({
        "apiVersion": "v1",
        "kind": "Secret",
        "metadata": {"name": name, "namespace": "telephony"},
        "type": "Opaque",
        "immutable": True,
        "data": {key: base64.b64encode(value.encode()).decode() for key, value in values.items()},
    }, sys.stdout)


if __name__ == "__main__":
    main()
