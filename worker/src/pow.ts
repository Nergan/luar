import { blake3 } from "@noble/hashes/blake3";

export function leadingZeroBits(hash: Uint8Array): number {
  let bits = 0;
  for (const byte of hash) {
    if (byte === 0) {
      bits += 8;
      continue;
    }
    bits += Math.clz32(byte) - 24;
    break;
  }
  return bits;
}

export function powHash(mailbox: Uint8Array, nonce: bigint): Uint8Array {
  const nonceBytes = new Uint8Array(8);
  const view = new DataView(nonceBytes.buffer);
  view.setBigUint64(0, nonce, true);
  const input = new Uint8Array(mailbox.length + 8);
  input.set(mailbox, 0);
  input.set(nonceBytes, mailbox.length);
  return blake3(input);
}

export function proofOk(mailbox: Uint8Array, nonce: bigint, bits: number): boolean {
  return leadingZeroBits(powHash(mailbox, nonce)) >= bits;
}

export function tokenHash(token: Uint8Array): Uint8Array {
  return blake3(token);
}

export function hashesEqual(left: Uint8Array, right: Uint8Array): boolean {
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let i = 0; i < left.length; i += 1) diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
  return diff === 0;
}

export function fromHex(text: string): Uint8Array | null {
  if (!/^[0-9a-fA-F]+$/.test(text) || text.length % 2 !== 0) return null;
  const out = new Uint8Array(text.length / 2);
  for (let i = 0; i < out.length; i += 1) {
    out[i] = Number.parseInt(text.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function toHex(bytes: Uint8Array): string {
  return [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

export function ipKey(ip: string): string {
  return toHex(blake3(new TextEncoder().encode(ip))).slice(0, 32);
}
