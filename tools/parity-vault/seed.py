# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

# registers the throwaway lab account on the loopback Vaultwarden and saves one login for 127.0.0.1
import urllib3; urllib3.disable_warnings()
import base64, hashlib, hmac, os, sys, uuid, requests
from cryptography.hazmat.primitives import hashes, padding
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.kdf.hkdf import HKDFExpand
from cryptography.hazmat.primitives import serialization

requests = requests.Session(); requests.verify = False
S = "https://127.0.0.1:8222"
EMAIL, PW, IT = "lab@parity.example", "parity-lab-vault-1", 600000
b64 = lambda b: base64.b64encode(b).decode()

def enc(key, data):
    iv = os.urandom(16)
    p = padding.PKCS7(128).padder(); data = p.update(data) + p.finalize()
    e = Cipher(algorithms.AES(key[:32]), modes.CBC(iv)).encryptor()
    ct = e.update(data) + e.finalize()
    mac = hmac.new(key[32:], iv + ct, hashlib.sha256).digest()
    return f"2.{b64(iv)}|{b64(ct)}|{b64(mac)}"

mk = hashlib.pbkdf2_hmac("sha256", PW.encode(), EMAIL.encode(), IT, 32)
mph = b64(hashlib.pbkdf2_hmac("sha256", mk, PW.encode(), 1, 32))
stretch = lambda info: HKDFExpand(hashes.SHA256(), 32, info.encode()).derive(mk)
smk = stretch("enc") + stretch("mac")
uk = os.urandom(64)
priv = rsa.generate_private_key(public_exponent=65537, key_size=2048)
pub = priv.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
pk = priv.private_bytes(serialization.Encoding.DER, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())
v = requests.post(S + "/identity/accounts/register/send-verification-email", json={"email": EMAIL, "name": "Lab", "receiveMarketingEmails": False})
print("verify", v.status_code, v.text[:100])
r = requests.post(S + "/identity/accounts/register/finish", json={
    "email": EMAIL, "emailVerificationToken": v.text.strip('"'), "masterPasswordHash": mph, "masterPasswordHint": None,
    "userSymmetricKey": enc(smk, uk), "kdf": 0, "kdfIterations": IT,
    "userAsymmetricKeys": {"publicKey": b64(pub), "encryptedPrivateKey": enc(uk, pk)}})
print("register", r.status_code, r.text[:200])
t = requests.post(S + "/identity/connect/token", data={
    "grant_type": "password", "username": EMAIL, "password": mph, "scope": "api offline_access",
    "client_id": "web", "deviceType": "10", "deviceIdentifier": str(uuid.uuid4()), "deviceName": "seed"})
print("token", t.status_code, t.text[:300])
tok = t.json()["access_token"]
uid = requests.get(S + "/api/accounts/profile", headers={"Authorization": "Bearer " + tok}).json()["id"]
c = requests.post(S + "/api/ciphers", headers={"Authorization": "Bearer " + tok}, json={
    "encryptedFor": uid, "type": 1, "name": enc(uk, b"Proof page"), "notes": None, "favorite": False, "folderId": None, "organizationId": None,
    "login": {"username": enc(uk, b"lab-user"), "password": enc(uk, b"lab-password-42"),
              "uris": [{"uri": enc(uk, b"http://127.0.0.1/"), "match": None}]}})
print("cipher", c.status_code)
sys.exit(0 if c.ok else 1)
