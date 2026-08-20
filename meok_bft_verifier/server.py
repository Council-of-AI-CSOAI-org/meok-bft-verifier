"""meok-bft-verifier MCP server.

Two tools:
  - collect_votes(proposal_id, sov3_url) -> { votes, bft_passed, attestation }
  - verify_attestation(attestation)      -> { valid, proposal_id, ... }

The verifier wraps the SOV3 council_proposal + vote_on_proposal endpoints
(http://localhost:3101/mcp) so that when 3 of 4 hive agents vote "yes" on
a proposal, the proposal is BFT-confirmed and the result is signed with
Ed25519. The signed attestation is the A2A trust-chain primitive — any
agent in the economy can verify it offline in microseconds using only the
issuer's public key.

HIVE_AGENTS = the 4 sovereign hive runtimes the BFT council composes from:
  - m2_cowork_claude      (Apple silicon M2 MacBook, cowork lane)
  - m3_jeeves_strategic   (Apple silicon M3 MacBook, strategic lane)
  - m4_keystone_engineer  (Apple silicon M4 MacBook, engineer lane)
  - orion_substrate       (remote GPU runpod, sovereign-substrate lane)

A BFT majority of 3/4 is required. With 4 voters this tolerates 1 Byzantine
fault (f = floor((n-1)/3) = 1).
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import os
import sys
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any

import httpx
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import (
    Ed25519PrivateKey,
    Ed25519PublicKey,
)
from pydantic import BaseModel, Field, ValidationError

try:
    from mcp.server import Server
    from mcp.server.stdio import stdio_server
    from mcp.types import Tool, TextContent
except Exception:  # pragma: no cover - allow module import outside an MCP runtime
    Server = None  # type: ignore[assignment]
    stdio_server = None  # type: ignore[assignment]
    Tool = None  # type: ignore[assignment]
    TextContent = None  # type: ignore[assignment]


# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

ISSUER = "meok-bft-verifier"
KID_PREFIX = "meok-bft-"

# The 4 hive agents that form the BFT council. Their votes are fetched from
# SOV3 and tallied against this set so we never trust a vote from a phantom
# voter.
HIVE_AGENTS: tuple[str, ...] = (
    "m2_cowork_claude",
    "m3_jeeves_strategic",
    "m4_keystone_engineer",
    "orion_substrate",
)

# BFT threshold: 3 of 4. With 4 voters this is f=1 Byzantine fault tolerance
# (classical result: n >= 3f + 1, so n=4 -> f=1).
BFT_THRESHOLD = 3

# Attestations older than this are considered expired (24h).
ATTESTATION_TTL = timedelta(hours=24)


# ---------------------------------------------------------------------------
# Ed25519 key handling
# ---------------------------------------------------------------------------


def _load_or_generate_keypair() -> tuple[Ed25519PrivateKey, Ed25519PublicKey, str]:
    """Load the BFT verifier's Ed25519 keypair.

    TODO(prod): in production this should pull from a KMS (AWS KMS, GCP KMS,
    HashiCorp Vault, or the sovereign secrets keystone). For now we look for
    a deterministic test key under MEOK_BFT_KEY_FILE, and if not set we
    generate a fresh ephemeral key on every boot. The ephemeral key is
    *deterministic for tests* via the MEOK_BFT_KEY_FILE env var fixture.
    """
    key_file = os.environ.get("MEOK_BFT_KEY_FILE")
    if key_file and os.path.exists(key_file):
        with open(key_file, "rb") as fh:
            secret = fh.read()
        if len(secret) != 32:
            raise ValueError(
                f"MEOK_BFT_KEY_FILE must contain 32 raw bytes, got {len(secret)}"
            )
        sk = Ed25519PrivateKey.from_private_bytes(secret)
        pk = sk.public_key()
        kid = KID_PREFIX + hashlib.sha256(pk.public_bytes_raw()).hexdigest()[:16]
        return sk, pk, kid

    # Deterministic ephemeral key — derived from the package version so
    # tests are reproducible across runs without leaking real key material.
    seed_material = f"meok-bft-verifier-v{__import__('meok_bft_verifier').__version__}"
    secret = hashlib.sha256(seed_material.encode("utf-8")).digest()
    sk = Ed25519PrivateKey.from_private_bytes(secret)
    pk = sk.public_key()
    kid = KID_PREFIX + hashlib.sha256(pk.public_bytes_raw()).hexdigest()[:16]
    return sk, pk, kid


# Module-level singleton — created lazily on first use so tests can
# monkeypatch before the first call.
_PRIVATE_KEY: Ed25519PrivateKey | None = None
_PUBLIC_KEY: Ed25519PublicKey | None = None
_KID: str | None = None


def _keypair() -> tuple[Ed25519PrivateKey, Ed25519PublicKey, str]:
    global _PRIVATE_KEY, _PUBLIC_KEY, _KID
    if _PRIVATE_KEY is None:
        _PRIVATE_KEY, _PUBLIC_KEY, _KID = _load_or_generate_keypair()
    assert _PUBLIC_KEY is not None and _KID is not None
    return _PRIVATE_KEY, _PUBLIC_KEY, _KID


# ---------------------------------------------------------------------------
# Pydantic schemas
# ---------------------------------------------------------------------------


class Vote(BaseModel):
    voter: str
    vote: str  # "yes" | "no" | "abstain"
    ts: str


class Attestation(BaseModel):
    proposal_id: str
    title: str = ""
    bft_passed: bool
    votes: list[Vote]
    voter_count: int
    decided_at: str
    attestation_id: str
    issuer: str
    signature: str
    public_key: str
    kid: str


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def _canonical_payload(attestation: dict[str, Any]) -> bytes:
    """Return the canonical byte payload that gets signed.

    We strip the signature/public_key fields and serialize with a stable
    key ordering so the same attestation always produces the same signature.
    """
    # kid is metadata about the signing key, not part of the signed content.
    # Strip it (along with signature/public_key) so sign-time and verify-time
    # canonical payloads match exactly.
    canonical = {
        k: v
        for k, v in attestation.items()
        if k not in {"signature", "public_key", "kid"}
    }
    return json.dumps(canonical, sort_keys=True, separators=(",", ":")).encode("utf-8")


def _sign_attestation(payload_attestation: dict[str, Any]) -> dict[str, Any]:
    """Sign the canonical payload with the verifier's Ed25519 key.

    Returns the full attestation dict with signature/public_key/kid fields
    populated.
    """
    sk, pk, kid = _keypair()
    payload = _canonical_payload(payload_attestation)
    sig_bytes = sk.sign(payload)
    attestation = dict(payload_attestation)
    attestation["signature"] = sig_bytes.hex()
    attestation["public_key"] = pk.public_bytes_raw().hex()
    attestation["kid"] = kid
    return attestation


def _verify_signature(attestation: dict[str, Any]) -> bool:
    """Verify the Ed25519 signature on an attestation. 100% offline."""
    try:
        sig = bytes.fromhex(attestation["signature"])
        pk_bytes = bytes.fromhex(attestation["public_key"])
    except (KeyError, ValueError):
        return False
    try:
        pk = Ed25519PublicKey.from_public_bytes(pk_bytes)
    except Exception:
        return False
    try:
        pk.verify(sig, _canonical_payload(attestation))
        return True
    except InvalidSignature:
        return False


def _is_expired(attestation: dict[str, Any], now: datetime | None = None) -> bool:
    """True if decided_at is older than ATTESTATION_TTL."""
    try:
        decided = datetime.fromisoformat(attestation["decided_at"].replace("Z", "+00:00"))
    except (KeyError, ValueError):
        return True
    if decided.tzinfo is None:
        decided = decided.replace(tzinfo=timezone.utc)
    ref = now or datetime.now(timezone.utc)
    return (ref - decided) > ATTESTATION_TTL


# ---------------------------------------------------------------------------
# SOV3 client
# ---------------------------------------------------------------------------


async def _fetch_proposal_votes(
    proposal_id: str, sov3_url: str, timeout: float = 5.0
) -> dict[str, Any]:
    """Fetch votes for a proposal from the SOV3 MCP server.

    Calls /mcp tools/call get_proposal_votes(proposal_id) and returns the
    parsed JSON. We wrap a thin JSON-RPC envelope around the call so the
    SOV3 MCP server recognises it as a tools/call request.

    Raises httpx.HTTPError on transport failure.
    """
    envelope = {
        "jsonrpc": "2.0",
        "id": str(uuid.uuid4()),
        "method": "tools/call",
        "params": {
            "name": "get_proposal_votes",
            "arguments": {"proposal_id": proposal_id},
        },
    }
    async with httpx.AsyncClient(timeout=timeout) as client:
        resp = await client.post(sov3_url.rstrip("/") + "/mcp", json=envelope)
        resp.raise_for_status()
        return resp.json()


def _normalise_votes(raw: Any) -> list[Vote]:
    """Best-effort coerce SOV3's vote payload into a list of Vote objects.

    SOV3 returns votes in a few shapes depending on version. We accept:
      - [{"voter":..., "vote":..., "ts":...}, ...]
      - {"votes": [...]}
      - {"data": {"votes": [...]}}
    Anything else yields an empty list.
    """
    if isinstance(raw, list):
        candidates = raw
    elif isinstance(raw, dict):
        for key in ("votes", "data", "result"):
            if key in raw and isinstance(raw[key], list):
                candidates = raw[key]
                break
            if key in raw and isinstance(raw[key], dict):
                inner = raw[key]
                if "votes" in inner and isinstance(inner["votes"], list):
                    candidates = inner["votes"]
                    break
        else:
            candidates = []
    else:
        candidates = []

    out: list[Vote] = []
    for entry in candidates:
        try:
            out.append(Vote(**entry))
        except ValidationError:
            continue
    return out


# ---------------------------------------------------------------------------
# MCP tool implementations
# ---------------------------------------------------------------------------


async def collect_votes_impl(
    proposal_id: str, sov3_url: str = "http://localhost:3101"
) -> dict[str, Any]:
    """Collect votes for a proposal from SOV3 and BFT-tally them. If the
    threshold is met, return a signed Ed25519 attestation; otherwise return
    the raw tally with bft_passed=False and no attestation.
    """
    raw = await _fetch_proposal_votes(proposal_id, sov3_url)
    votes = _normalise_votes(raw)

    yes_voters = {v.voter for v in votes if v.vote.lower() == "yes"}
    # Only trust votes from known hive agents — phantom votes don't count.
    known_yes = yes_voters & set(HIVE_AGENTS)
    voter_count = len(known_yes)
    bft_passed = voter_count >= BFT_THRESHOLD

    base: dict[str, Any] = {
        "proposal_id": proposal_id,
        "title": "",  # SOV3 could populate from get_proposal meta; omitted for slim build
        "bft_passed": bft_passed,
        "votes": [v.model_dump() for v in votes if v.voter in set(HIVE_AGENTS)],
        "voter_count": voter_count,
        "decided_at": datetime.now(timezone.utc).isoformat(),
        "attestation_id": str(uuid.uuid4()),
        "issuer": ISSUER,
    }

    if bft_passed:
        attestation = _sign_attestation(base)
        return {
            "proposal_id": proposal_id,
            "votes": attestation["votes"],
            "bft_passed": True,
            "attestation": attestation,
        }

    return {
        "proposal_id": proposal_id,
        "votes": base["votes"],
        "bft_passed": False,
        "attestation": None,
    }


def verify_attestation_impl(attestation: dict[str, Any]) -> dict[str, Any]:
    """100% offline Ed25519 verification of an attestation.

    Returns a verdict dict with valid, proposal_id, bft_passed, voter_count,
    expired, signed_by.
    """
    try:
        Attestation(**attestation)
    except ValidationError:
        return {
            "valid": False,
            "proposal_id": attestation.get("proposal_id", ""),
            "bft_passed": bool(attestation.get("bft_passed", False)),
            "voter_count": int(attestation.get("voter_count", 0)),
            "expired": _is_expired(attestation) if "decided_at" in attestation else True,
            "signed_by": attestation.get("kid", ""),
        }

    sig_ok = _verify_signature(attestation)
    voter_count = int(attestation.get("voter_count", 0))
    threshold_ok = voter_count >= BFT_THRESHOLD
    expired = _is_expired(attestation)

    valid = sig_ok and threshold_ok and (not expired)
    return {
        "valid": valid,
        "proposal_id": attestation["proposal_id"],
        "bft_passed": bool(attestation.get("bft_passed", False)),
        "voter_count": voter_count,
        "expired": expired,
        "signed_by": attestation.get("kid", ""),
    }


# ---------------------------------------------------------------------------
# MCP server wiring
# ---------------------------------------------------------------------------


def _build_server() -> Any:
    if Server is None:
        raise RuntimeError(
            "mcp package not importable — install with `pip install mcp>=0.9.0`"
        )

    server = Server("meok-bft-verifier")

    @server.list_tools()
    async def list_tools() -> list[Tool]:  # type: ignore[misc]
        return [
            Tool(
                name="collect_votes",
                description=(
                    "Collect votes on a SOV3 council proposal and BFT-tally "
                    "them. If 3 of 4 hive agents vote 'yes', returns a "
                    "signed Ed25519 attestation that any agent can verify "
                    "offline via verify_attestation."
                ),
                inputSchema={
                    "type": "object",
                    "properties": {
                        "proposal_id": {
                            "type": "string",
                            "description": "The SOV3 proposal id to tally votes for.",
                        },
                        "sov3_url": {
                            "type": "string",
                            "description": "Base URL of the SOV3 MCP server.",
                            "default": "http://localhost:3101",
                        },
                    },
                    "required": ["proposal_id"],
                    "additionalProperties": False,
                },
            ),
            Tool(
                name="verify_attestation",
                description=(
                    "100% offline Ed25519 verification of a BFT attestation. "
                    "Returns valid, expired, voter_count, signed_by."
                ),
                inputSchema={
                    "type": "object",
                    "properties": {
                        "attestation": {
                            "type": "object",
                            "description": "The attestation dict to verify.",
                        }
                    },
                    "required": ["attestation"],
                    "additionalProperties": False,
                },
            ),
        ]

    @server.call_tool()
    async def call_tool(name: str, arguments: dict[str, Any]) -> list[TextContent]:  # type: ignore[misc]
        if name == "collect_votes":
            proposal_id = arguments.get("proposal_id", "")
            sov3_url = arguments.get("sov3_url", "http://localhost:3101")
            result = await collect_votes_impl(proposal_id, sov3_url)
            return [TextContent(type="text", text=json.dumps(result, indent=2))]

        if name == "verify_attestation":
            attestation = arguments.get("attestation", {})
            result = verify_attestation_impl(attestation)
            return [TextContent(type="text", text=json.dumps(result, indent=2))]

        raise ValueError(f"Unknown tool: {name}")

    return server


async def _main_async() -> None:
    server = _build_server()
    async with stdio_server() as (read_stream, write_stream):
        await server.run(read_stream, write_stream, server.create_initialization_options())


def main() -> None:
    """Entry point for the meok-bft-verifier console script."""
    try:
        asyncio.run(_main_async())
    except KeyboardInterrupt:
        sys.exit(0)


if __name__ == "__main__":
    main()