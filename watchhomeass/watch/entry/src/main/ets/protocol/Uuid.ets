/**
 * RFC 4122 UUIDv4 validator and formatter matching gateway api.go uuidV4().
 */

const UUID_V4_RE: RegExp = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const HEX: string = '0123456789abcdef';

export function isUuidV4(value: string): boolean {
  return UUID_V4_RE.test(value);
}

function byteToHex(value: number): string {
  const hi: number = (value >> 4) & 0x0f;
  const lo: number = value & 0x0f;
  return HEX.charAt(hi) + HEX.charAt(lo);
}

export function formatUuidV4FromBytes(input: Uint8Array): string {
  if (input.length !== 16) {
    throw new Error('UUIDv4 requires exactly 16 bytes');
  }
  const b: Uint8Array = new Uint8Array(16);
  for (let i: number = 0; i < 16; i++) {
    b[i] = input[i];
  }
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;

  let out: string = '';
  for (let i: number = 0; i < 16; i++) {
    if (i === 4 || i === 6 || i === 8 || i === 10) {
      out += '-';
    }
    out += byteToHex(b[i]);
  }
  return out;
}
