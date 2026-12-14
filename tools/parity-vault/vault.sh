#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# up: a throwaway Vaultwarden on https://127.0.0.1:8222 (self-signed, volatile) seeded for the parityshots self-test
# down: removes it. Needs docker (colima); the self-test accepts only this certificate, only on 127.0.0.1
set -eu
dir=~/.cache/artemis/parityproof
case ${1-} in
up)
	mkdir -p $dir/vault
	[[ -f $dir/vault/cert.pem ]] || openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=127.0.0.1 \
		-addext subjectAltName=IP:127.0.0.1 -keyout $dir/vault/key.pem -out $dir/vault/cert.pem 2>/dev/null
	docker rm -f parity-vw >/dev/null 2>&1 || true
	docker run -d --name parity-vw -p 127.0.0.1:8222:80 -v $dir/vault:/ssl:ro \
		-e ROCKET_TLS='{certs="/ssl/cert.pem",key="/ssl/key.pem"}' -e SIGNUPS_ALLOWED=true \
		-e I_REALLY_WANT_VOLATILE_STORAGE=true -e DOMAIN=https://127.0.0.1:8222 vaultwarden/server:latest >/dev/null
	until curl -ksf https://127.0.0.1:8222/alive >/dev/null; do sleep 1; done
	[[ -x $dir/venv/bin/python ]] || { python3 -m venv $dir/venv && $dir/venv/bin/pip -q install cryptography requests; }
	$dir/venv/bin/python -I ${0:A:h}/seed.py ;;
down)
	docker rm -f parity-vw >/dev/null 2>&1 || true
	rm -rf $dir/vault $dir/venv ;;
*) echo "usage: ${0:t} up|down" >&2; exit 2 ;;
esac
