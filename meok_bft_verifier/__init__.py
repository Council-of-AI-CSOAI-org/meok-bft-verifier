"""meok-bft-verifier — BFT council verifier MCP for the MEOK sovereign hive.

Wraps the SOV3 council_proposal + vote_on_proposal endpoints so that when 3
of 4 hive agents vote "yes" on a proposal, the proposal is BFT-confirmed and
the result is signed with Ed25519. The signed attestation is the trust-chain
primitive the A2A economy can verify offline in microseconds.
"""

__version__ = "1.0.0"