#!/usr/bin/env python3
"""
R6X9 - Local SSL/TLS Certificate & iOS Configuration Profile Generator
Generates:
  - ssl_certs/R6X9_RootCA.key & ssl_certs/R6X9_RootCA.crt (10-year Root CA)
  - ssl_certs/R6X9_Server.key & ssl_certs/R6X9_Server.crt (SANs: localhost, 127.0.0.1, r6x9.local)
  - ssl_certs/R6X9_SSL_Profile.mobileconfig (Apple iOS Root CA Profile)
"""

from __future__ import annotations

import datetime
import ipaddress
import plistlib
import socket
import subprocess
import sys
import uuid
from pathlib import Path

try:
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID
except ImportError:
    print("[R6X9] cryptography not found. Installing cryptography...")
    subprocess.check_call([sys.executable, "-m", "pip", "install", "cryptography"])
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID


def detect_lan_ip() -> str | None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        return None
    finally:
        sock.close()
    return None


def main() -> None:
    root = Path(__file__).resolve().parent
    out_dir = root / "ssl_certs"
    out_dir.mkdir(parents=True, exist_ok=True)

    now = datetime.datetime.now(datetime.timezone.utc)

    # 1. Generate 10-year Root CA (CN=R6X9 Root CA)
    ca_key = rsa.generate_private_key(public_exponent=65537, key_size=4096)
    ca_subject = x509.Name(
        [
            x509.NameAttribute(NameOID.COMMON_NAME, "R6X9 Root CA"),
            x509.NameAttribute(NameOID.ORGANIZATION_NAME, "R6X9"),
            x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, "R6X9 Security"),
        ]
    )

    ca_cert = (
        x509.CertificateBuilder()
        .subject_name(ca_subject)
        .issuer_name(ca_subject)
        .public_key(ca_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=3650))
        .add_extension(x509.BasicConstraints(ca=True, path_length=None), critical=True)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True,
                content_commitment=False,
                key_encipherment=False,
                data_encipherment=False,
                key_agreement=False,
                key_cert_sign=True,
                crl_sign=True,
                encipher_only=False,
                decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(
            x509.SubjectKeyIdentifier.from_public_key(ca_key.public_key()),
            critical=False,
        )
        .sign(private_key=ca_key, algorithm=hashes.SHA256())
    )

    ca_key_path = out_dir / "R6X9_RootCA.key"
    ca_crt_path = out_dir / "R6X9_RootCA.crt"

    ca_key_path.write_bytes(
        ca_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.TraditionalOpenSSL,
            encryption_algorithm=serialization.NoEncryption(),
        )
    )
    ca_crt_path.write_bytes(ca_cert.public_bytes(serialization.Encoding.PEM))

    # 2. Generate Server Certificate signed by R6X9 Root CA
    # Validity <= 825 days to comply with iOS 13+ / iOS 17+ TLS requirements.
    srv_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    srv_subject = x509.Name(
        [
            x509.NameAttribute(NameOID.COMMON_NAME, "r6x9.local"),
            x509.NameAttribute(NameOID.ORGANIZATION_NAME, "R6X9"),
            x509.NameAttribute(NameOID.ORGANIZATIONAL_UNIT_NAME, "R6X9 Bridge"),
        ]
    )

    san_entries: list[x509.GeneralName] = [
        x509.DNSName("localhost"),
        x509.DNSName("r6x9.local"),
        x509.IPAddress(ipaddress.IPv4Address("127.0.0.1")),
    ]
    lan_ip = detect_lan_ip()
    if lan_ip:
        try:
            san_entries.append(x509.IPAddress(ipaddress.IPv4Address(lan_ip)))
        except ValueError:
            pass

    srv_cert = (
        x509.CertificateBuilder()
        .subject_name(srv_subject)
        .issuer_name(ca_cert.subject)
        .public_key(srv_key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(days=1))
        .not_valid_after(now + datetime.timedelta(days=820))
        .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
        .add_extension(
            x509.KeyUsage(
                digital_signature=True,
                content_commitment=False,
                key_encipherment=True,
                data_encipherment=False,
                key_agreement=False,
                key_cert_sign=False,
                crl_sign=False,
                encipher_only=False,
                decipher_only=False,
            ),
            critical=True,
        )
        .add_extension(
            x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH]),
            critical=False,
        )
        .add_extension(x509.SubjectAlternativeName(san_entries), critical=False)
        .add_extension(
            x509.SubjectKeyIdentifier.from_public_key(srv_key.public_key()),
            critical=False,
        )
        .add_extension(
            x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()),
            critical=False,
        )
        .sign(private_key=ca_key, algorithm=hashes.SHA256())
    )

    srv_key_path = out_dir / "R6X9_Server.key"
    srv_crt_path = out_dir / "R6X9_Server.crt"

    srv_key_path.write_bytes(
        srv_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.TraditionalOpenSSL,
            encryption_algorithm=serialization.NoEncryption(),
        )
    )
    srv_crt_path.write_bytes(srv_cert.public_bytes(serialization.Encoding.PEM))

    # 3. Generate Apple iOS .mobileconfig Profile embedding Root CA DER in base64
    ca_der_bytes = ca_cert.public_bytes(serialization.Encoding.DER)
    profile = {
        "PayloadContent": [
            {
                "PayloadCertificateFileName": "R6X9_RootCA.crt",
                "PayloadContent": ca_der_bytes,
                "PayloadDescription": "Installs the R6X9 Root CA certificate for local TLS encryption.",
                "PayloadDisplayName": "R6X9 Root CA",
                "PayloadIdentifier": "com.r6x9.gps.cert.rootca",
                "PayloadOrganization": "R6X9",
                "PayloadType": "com.apple.security.root",
                "PayloadUUID": str(uuid.uuid4()).upper(),
                "PayloadVersion": 1,
            }
        ],
        "PayloadDescription": "R6X9 Local SSL/TLS Trust Profile for secure communication with R6X9 Bridge & License Server.",
        "PayloadDisplayName": "R6X9 SSL Trust Profile",
        "PayloadIdentifier": "com.r6x9.gps.ssl-profile",
        "PayloadOrganization": "R6X9",
        "PayloadRemovalDisallowed": False,
        "PayloadType": "Configuration",
        "PayloadUUID": str(uuid.uuid4()).upper(),
        "PayloadVersion": 1,
    }

    profile_path = out_dir / "R6X9_SSL_Profile.mobileconfig"
    profile_path.write_bytes(plistlib.dumps(profile, fmt=plistlib.FMT_XML, sort_keys=True))

    print("[R6X9] SSL/TLS artifacts generated successfully:")
    print(f"  - {ca_key_path}")
    print(f"  - {ca_crt_path}")
    print(f"  - {srv_key_path}")
    print(f"  - {srv_crt_path} (SANs: localhost, r6x9.local, 127.0.0.1{f', {lan_ip}' if lan_ip else ''})")
    print(f"  - {profile_path}")


if __name__ == "__main__":
    main()
